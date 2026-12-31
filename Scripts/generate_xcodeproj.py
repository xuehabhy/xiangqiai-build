#!/usr/bin/env python3
"""Deterministically generate XiangqiAI.xcodeproj (App + ReplayKit Broadcast Extension + Tests)
without requiring XcodeGen. Supports:
  BUNDLE_ID         Base bundle identifier (extension gets "<BUNDLE_ID>.broadcast")
  DEVELOPMENT_TEAM  Optional Apple Team ID to bake into build settings
"""
import hashlib
import os
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_DIR = ROOT / "App"
EXT_DIR = ROOT / "BroadcastExtension"
TEST_DIR = ROOT / "Tests" / "XiangqiAITests"
PROJ_DIR = ROOT / "XiangqiAI.xcodeproj"
SCHEME_DIR = PROJ_DIR / "xcshareddata" / "xcschemes"

BUNDLE_ID = os.environ.get("BUNDLE_ID", "com.example.XiangqiAI")
EXT_BUNDLE_ID = BUNDLE_ID + ".broadcast"
TEAM_ID = os.environ.get("DEVELOPMENT_TEAM", "")


def uid(*parts: str) -> str:
    return hashlib.md5(("::".join(parts)).encode("utf-8")).hexdigest()[:24].upper()


def q(value) -> str:
    import re
    if isinstance(value, bool):
        return "YES" if value else "NO"
    if isinstance(value, int):
        return str(value)
    s = str(value)
    if re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_]*", s):
        return s
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def dict_block(d: dict, indent: int) -> str:
    pad = "\t" * indent
    lines = ["{"]
    for k, v in d.items():
        if isinstance(v, dict):
            lines.append(f"{pad}\t{k} = " + dict_block(v, indent + 1) + ";")
        elif isinstance(v, list):
            items = [q(i) for i in v]
            lines.append(f"{pad}\t{k} = (" + (", ".join(items)) + ("," if items else "") + ");")
        else:
            lines.append(f"{pad}\t{k} = {q(v)};")
    lines.append(pad + "}")
    return "\n".join(lines)


# Collect sources
swift_sources = sorted(str(p.relative_to(ROOT)) for p in APP_DIR.rglob("*.swift"))
other_sources = sorted(
    str(p.relative_to(ROOT))
    for ext in ("*.mm", "*.cpp")
    for p in APP_DIR.rglob(ext)
)
app_sources = sorted(swift_sources + other_sources)
ext_sources = sorted(str(p.relative_to(ROOT)) for p in EXT_DIR.rglob("*.swift"))
test_sources = sorted(str(p.relative_to(ROOT)) for p in TEST_DIR.rglob("*.swift"))

header_files = sorted(
    str(p.relative_to(ROOT))
    for ext in ("*.h", "*.hpp")
    for p in APP_DIR.rglob(ext)
)

all_refs = sorted(set(app_sources + ext_sources + test_sources + header_files + [
    "App/Info.plist",
    "App/Resources/pikafish.nnue",
    "BroadcastExtension/Info.plist",
    "Frameworks/PikafishEngine.xcframework",
]))

file_type_map = {
    ".swift": "sourcecode.swift",
    ".mm": "sourcecode.cpp.objcpp",
    ".cpp": "sourcecode.cpp.cpp",
    ".h": "sourcecode.c.h",
    ".hpp": "sourcecode.c.h",
    ".plist": "text.plist.xml",
    ".nnue": "file",
    ".xcframework": "wrapper.xcframework",
}

APP_TARGET_UID = uid("target", "app")
EXT_TARGET_UID = uid("target", "ext")
TEST_TARGET_UID = uid("target", "test")
APP_PRODUCT_UID = uid("product", "app")
EXT_PRODUCT_UID = uid("product", "ext")
TEST_PRODUCT_UID = uid("product", "test")

sections = {k: [] for k in [
    "PBXBuildFile", "PBXContainerItemProxy", "PBXCopyFilesBuildPhase", "PBXFileReference",
    "PBXFrameworksBuildPhase", "PBXGroup", "PBXNativeTarget", "PBXProject", "PBXResourcesBuildPhase",
    "PBXSourcesBuildPhase", "PBXTargetDependency", "XCBuildConfiguration", "XCConfigurationList"
]}

# Build files
app_source_bf = []
for path in app_sources:
    bf = uid("bf", "app", path)
    app_source_bf.append(bf)
    sections["PBXBuildFile"].append(
        f"\t\t{bf} /* {Path(path).name} in Sources */ = {{isa = PBXBuildFile; fileRef = {uid('file', path)}; }};"
    )

ext_source_bf = []
for path in ext_sources:
    bf = uid("bf", "ext", path)
    ext_source_bf.append(bf)
    sections["PBXBuildFile"].append(
        f"\t\t{bf} /* {Path(path).name} in Sources */ = {{isa = PBXBuildFile; fileRef = {uid('file', path)}; }};"
    )

app_resource_bf = uid("bf", "res", "nnue")
sections["PBXBuildFile"].append(
    f"\t\t{app_resource_bf} /* pikafish.nnue in Resources */ = {{isa = PBXBuildFile; fileRef = {uid('file', 'App/Resources/pikafish.nnue')}; }};"
)

framework_bf = uid("bf", "fw", "xcframework")
sections["PBXBuildFile"].append(
    f"\t\t{framework_bf} /* PikafishEngine.xcframework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {uid('file', 'Frameworks/PikafishEngine.xcframework')}; }};"
)

embed_ext_bf = uid("bf", "embed", "ext")
sections["PBXBuildFile"].append(
    f"\t\t{embed_ext_bf} /* XiangqiBroadcast.appex in Embed App Extensions */ = {{isa = PBXBuildFile; fileRef = {EXT_PRODUCT_UID} /* XiangqiBroadcast.appex */; settings = {{ATTRIBUTES = (CodeSignOnCopy, RemoveHeadersOnCopy, ); }}; }};"
)

test_source_bf = []
for path in test_sources:
    bf = uid("bf", "test", path)
    test_source_bf.append(bf)
    sections["PBXBuildFile"].append(
        f"\t\t{bf} /* {Path(path).name} in Sources */ = {{isa = PBXBuildFile; fileRef = {uid('file', path)}; }};"
    )

sections["PBXBuildFile"] = sorted(sections["PBXBuildFile"])

# File references
for path in all_refs:
    ext = Path(path).suffix
    ftype = file_type_map[ext]
    extra = ", includeInIndex = 0" if ext == ".xcframework" else ""
    sections["PBXFileReference"].append(
        f"\t\t{uid('file', path)} /* {Path(path).name} */ = {{isa = PBXFileReference; lastKnownFileType = {ftype}; path = {q(Path(path).name)}; sourceTree = \"<group>\"{extra}; }};"
    )
sections["PBXFileReference"] += [
    f"\t\t{APP_PRODUCT_UID} /* XiangqiAI.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = XiangqiAI.app; sourceTree = BUILT_PRODUCTS_DIR; }};",
    f"\t\t{EXT_PRODUCT_UID} /* XiangqiBroadcast.appex */ = {{isa = PBXFileReference; explicitFileType = \"wrapper.app-extension\"; includeInIndex = 0; path = XiangqiBroadcast.appex; sourceTree = BUILT_PRODUCTS_DIR; }};",
    f"\t\t{TEST_PRODUCT_UID} /* XiangqiAITests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = XiangqiAITests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};",
]
sections["PBXFileReference"] = sorted(sections["PBXFileReference"][:len(all_refs)]) + sections["PBXFileReference"][len(all_refs):]

# Groups: clean tree mirrored from directory structure
children_map = defaultdict(list)
dir_set = {"."}
for path in all_refs:
    parent = str(Path(path).parent)
    while parent and parent not in dir_set:
        dir_set.add(parent)
        parent = str(Path(parent).parent)
for d in list(dir_set):
    if d == ".":
        continue
    parent = str(Path(d).parent)
    children_map[parent].append(("dir", d))
for path in all_refs:
    children_map[str(Path(path).parent)].append(("file", path))

products_group_uid = uid("group", "Products")
main_group_uid = uid("group", "ROOT")


def render_group(d: str) -> str:
    gu = main_group_uid if d == "." else uid("group", d)
    kids = sorted(children_map.get(d, []), key=lambda x: (0 if x[0] == "dir" else 1, x[1]))
    kid_refs = []
    for kind, val in kids:
        if kind == "dir":
            child_uid = uid("group", val)
            name = Path(val).name
        else:
            child_uid = uid("file", val)
            name = Path(val).name
        kid_refs.append(f"\t\t\t\t{child_uid} /* {name} */")
    extra_prod = [f"\t\t\t\t{products_group_uid} /* Products */"] if d == "." else []
    all_kids = kid_refs + extra_prod
    body = "\n".join(k + "," for k in all_kids)
    label = Path(d).name if d != "." else "Root"
    path_line = f"\n\t\t\tpath = {q(Path(d).name)};" if d != "." else ""
    return (f"\t\t{gu} /* {label} */ = {{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n{body}"
            f"\n\t\t\t);{path_line}\n\t\t\tsourceTree = \"<group>\";\n\t\t}};")


group_lines = [render_group(d) for d in sorted(dir_set)]
group_lines.append(
    f"\t\t{products_group_uid} /* Products */ = {{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n"
    f"\t\t\t\t{APP_PRODUCT_UID} /* XiangqiAI.app */,\n\t\t\t\t{EXT_PRODUCT_UID} /* XiangqiBroadcast.appex */,\n"
    f"\t\t\t\t{TEST_PRODUCT_UID} /* XiangqiAITests.xctest */,\n"
    f"\t\t\t);\n\t\t\tname = Products;\n\t\t\tsourceTree = \"<group>\";\n\t\t}};"
)
sections["PBXGroup"] = sorted(group_lines)

# Build phases
app_sources_phase = uid("phase", "app_sources")
app_fw_phase = uid("phase", "app_fw")
app_res_phase = uid("phase", "app_res")
app_embed_phase = uid("phase", "app_embed_ext")

ext_sources_phase = uid("phase", "ext_sources")
ext_fw_phase = uid("phase", "ext_fw")
ext_res_phase = uid("phase", "ext_res")

test_sources_phase = uid("phase", "test_sources")
test_fw_phase = uid("phase", "test_fw")
test_res_phase = uid("phase", "test_res")

sections["PBXSourcesBuildPhase"] = [
    f"\t\t{app_sources_phase} /* Sources */ = {{\n\t\t\tisa = PBXSourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n"
    + "".join(f"\t\t\t\t{b} /* {Path(p).name} in Sources */,\n" for b, p in zip(app_source_bf, app_sources))
    + "\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t};",
    f"\t\t{ext_sources_phase} /* Sources */ = {{\n\t\t\tisa = PBXSourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n"
    + "".join(f"\t\t\t\t{b} /* {Path(p).name} in Sources */,\n" for b, p in zip(ext_source_bf, ext_sources))
    + "\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t};",
    f"\t\t{test_sources_phase} /* Sources */ = {{\n\t\t\tisa = PBXSourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n"
    + "".join(f"\t\t\t\t{b} /* {Path(p).name} in Sources */,\n" for b, p in zip(test_source_bf, test_sources))
    + "\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t};",
]

sections["PBXFrameworksBuildPhase"] = [
    f"\t\t{app_fw_phase} /* Frameworks */ = {{\n\t\t\tisa = PBXFrameworksBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n\t\t\t\t{framework_bf} /* PikafishEngine.xcframework in Frameworks */,\n\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}};",
    f"\t\t{ext_fw_phase} /* Frameworks */ = {{\n\t\t\tisa = PBXFrameworksBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}};",
    f"\t\t{test_fw_phase} /* Frameworks */ = {{\n\t\t\tisa = PBXFrameworksBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}};",
]

sections["PBXResourcesBuildPhase"] = [
    f"\t\t{app_res_phase} /* Resources */ = {{\n\t\t\tisa = PBXResourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n\t\t\t\t{app_resource_bf} /* pikafish.nnue in Resources */,\n\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}};",
    f"\t\t{ext_res_phase} /* Resources */ = {{\n\t\t\tisa = PBXResourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}};",
    f"\t\t{test_res_phase} /* Resources */ = {{\n\t\t\tisa = PBXResourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = (\n\t\t\t);\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}};",
]

sections["PBXCopyFilesBuildPhase"] = [
    f"\t\t{app_embed_phase} /* Embed App Extensions */ = {{\n\t\t\tisa = PBXCopyFilesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tdstPath = \"\";\n\t\t\tdstSubfolderSpec = 13;\n\t\t\tfiles = (\n\t\t\t\t{embed_ext_bf} /* XiangqiBroadcast.appex in Embed App Extensions */,\n\t\t\t);\n\t\t\tname = \"Embed App Extensions\";\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}};",
]

# Target dependencies & proxies
app_dep_proxy = uid("proxy", "app_to_ext")
app_dep_uid = uid("dep", "app_to_ext")
test_proxy_uid = uid("proxy", "test_to_app")
test_dep_uid = uid("dep", "test_to_app")

sections["PBXContainerItemProxy"] = [
    f"\t\t{app_dep_proxy} /* PBXContainerItemProxy */ = {{\n\t\t\tisa = PBXContainerItemProxy;\n\t\t\tcontainerPortal = {uid('project')} /* Project object */;\n\t\t\tproxyType = 1;\n\t\t\tremoteGlobalIDString = {EXT_TARGET_UID};\n\t\t\tremoteInfo = XiangqiBroadcast;\n\t\t}};",
    f"\t\t{test_proxy_uid} /* PBXContainerItemProxy */ = {{\n\t\t\tisa = PBXContainerItemProxy;\n\t\t\tcontainerPortal = {uid('project')} /* Project object */;\n\t\t\tproxyType = 1;\n\t\t\tremoteGlobalIDString = {APP_TARGET_UID};\n\t\t\tremoteInfo = XiangqiAI;\n\t\t}};",
]
sections["PBXTargetDependency"] = [
    f"\t\t{app_dep_uid} /* PBXTargetDependency */ = {{\n\t\t\tisa = PBXTargetDependency;\n\t\t\ttarget = {EXT_TARGET_UID} /* XiangqiBroadcast */;\n\t\t\ttargetProxy = {app_dep_proxy} /* PBXContainerItemProxy */;\n\t\t}};",
    f"\t\t{test_dep_uid} /* PBXTargetDependency */ = {{\n\t\t\tisa = PBXTargetDependency;\n\t\t\ttarget = {APP_TARGET_UID} /* XiangqiAI */;\n\t\t\ttargetProxy = {test_proxy_uid} /* PBXContainerItemProxy */;\n\t\t}};",
]

sections["PBXNativeTarget"] = [
    f"""\t\t{APP_TARGET_UID} /* XiangqiAI */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {uid('cfglist', 'app')} /* Build configuration list for PBXNativeTarget "XiangqiAI" */;
\t\t\tbuildPhases = (
\t\t\t\t{app_sources_phase} /* Sources */,
\t\t\t\t{app_fw_phase} /* Frameworks */,
\t\t\t\t{app_res_phase} /* Resources */,
\t\t\t\t{app_embed_phase} /* Embed App Extensions */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{app_dep_uid} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = XiangqiAI;
\t\t\tproductName = XiangqiAI;
\t\t\tproductReference = {APP_PRODUCT_UID} /* XiangqiAI.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};""",
    f"""\t\t{EXT_TARGET_UID} /* XiangqiBroadcast */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {uid('cfglist', 'ext')} /* Build configuration list for PBXNativeTarget "XiangqiBroadcast" */;
\t\t\tbuildPhases = (
\t\t\t\t{ext_sources_phase} /* Sources */,
\t\t\t\t{ext_fw_phase} /* Frameworks */,
\t\t\t\t{ext_res_phase} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = XiangqiBroadcast;
\t\t\tproductName = XiangqiBroadcast;
\t\t\tproductReference = {EXT_PRODUCT_UID} /* XiangqiBroadcast.appex */;
\t\t\tproductType = "com.apple.product-type.app-extension";
\t\t}};""",
    f"""\t\t{TEST_TARGET_UID} /* XiangqiAITests */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {uid('cfglist', 'test')} /* Build configuration list for PBXNativeTarget "XiangqiAITests" */;
\t\t\tbuildPhases = (
\t\t\t\t{test_sources_phase} /* Sources */,
\t\t\t\t{test_fw_phase} /* Frameworks */,
\t\t\t\t{test_res_phase} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{test_dep_uid} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = XiangqiAITests;
\t\t\tproductName = XiangqiAITests;
\t\t\tproductReference = {TEST_PRODUCT_UID} /* XiangqiAITests.xctest */;
\t\t\tproductType = "com.apple.product-type.bundle.unit-test";
\t\t}};""",
]

sections["PBXProject"] = [
    f"""\t\t{uid('project')} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 2700;
\t\t\t\tLastUpgradeCheck = 2700;
\t\t\t\tTargetAttributes = {{
\t\t\t\t\t{APP_TARGET_UID} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 27.0;
\t\t\t\t\t}};
\t\t\t\t\t{EXT_TARGET_UID} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 27.0;
\t\t\t\t\t}};
\t\t\t\t\t{TEST_TARGET_UID} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 27.0;
\t\t\t\t\t\tTestTargetID = {APP_TARGET_UID};
\t\t\t\t\t}};
\t\t\t\t}};
\t\t\t}};
\t\t\tbuildConfigurationList = {uid('cfglist', 'project')} /* Build configuration list for PBXProject "XiangqiAI" */;
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = zh_CN;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\tzh_CN,
\t\t\t\tBase,
\t\t\t\ten,
\t\t\t);
\t\t\tmainGroup = {main_group_uid};
\t\t\tproductRefGroup = {products_group_uid} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{APP_TARGET_UID} /* XiangqiAI */,
\t\t\t\t{EXT_TARGET_UID} /* XiangqiBroadcast */,
\t\t\t\t{TEST_TARGET_UID} /* XiangqiAITests */,
\t\t\t);
\t\t}};"""
]

# Build configurations
proj_common_debug = {
    "ALWAYS_SEARCH_USER_PATHS": "NO",
    "CLANG_ENABLE_MODULES": "YES",
    "CLANG_ENABLE_OBJC_ARC": "YES",
    "CLANG_CXX_LANGUAGE_STANDARD": "c++17",
    "CLANG_CXX_LIBRARY": "libc++",
    "COPY_PHASE_STRIP": "NO",
    "DEBUG_INFORMATION_FORMAT": "dwarf",
    "ENABLE_STRICT_OBJC_MSGSEND": "YES",
    "ENABLE_TESTABILITY": "YES",
    "GCC_C_LANGUAGE_STANDARD": "gnu17",
    "GCC_NO_COMMON_BLOCKS": "YES",
    "GCC_OPTIMIZATION_LEVEL": 0,
    "ONLY_ACTIVE_ARCH": "YES",
    "SDKROOT": "iphoneos",
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG",
    "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
}
proj_common_release = dict(proj_common_debug)
proj_common_release.update({
    "COPY_PHASE_STRIP": "YES",
    "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
    "ENABLE_NS_ASSERTIONS": "NO",
    "SWIFT_COMPILATION_MODE": "wholemodule",
    "SWIFT_OPTIMIZATION_LEVEL": "-O",
    "VALIDATE_PRODUCT": "YES",
})
proj_common_debug.pop("VALIDATE_PRODUCT", None)

app_cfg = {
    "CODE_SIGN_STYLE": "Automatic",
    "CURRENT_PROJECT_VERSION": 1,
    "DEVELOPMENT_TEAM": TEAM_ID,
    "GENERATE_INFOPLIST_FILE": "NO",
    "INFOPLIST_FILE": "App/Info.plist",
    "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
    "MARKETING_VERSION": "0.1.0",
    "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE_ID,
    "PRODUCT_NAME": "$(TARGET_NAME)",
    "SWIFT_EMIT_LOC_STRINGS": "YES",
    "SWIFT_OBJC_BRIDGING_HEADER": "App/Engine/BridgingHeader.h",
    "SWIFT_VERSION": "5.0",
    "TARGETED_DEVICE_FAMILY": "1,2",
    "HEADER_SEARCH_PATHS": ["$(SRCROOT)/App/Engine", "$(SRCROOT)/Vendor/Pikafish/src/**"],
    "GCC_PREPROCESSOR_DEFINITIONS": ["$(inherited)", "IS_64BIT=1", "USE_POPCNT=1", "USE_NEON=8", "USE_NEON_DOTPROD=1"],
    "CLANG_CXX_LANGUAGE_STANDARD": "c++17",
}

ext_cfg = {
    "APPLICATION_EXTENSION_API_ONLY": "YES",
    "CODE_SIGN_STYLE": "Automatic",
    "CURRENT_PROJECT_VERSION": 1,
    "DEVELOPMENT_TEAM": TEAM_ID,
    "GENERATE_INFOPLIST_FILE": "NO",
    "INFOPLIST_FILE": "BroadcastExtension/Info.plist",
    "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
    "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/../../Frameworks", "@executable_path/Frameworks"],
    "MARKETING_VERSION": "0.1.0",
    "PRODUCT_BUNDLE_IDENTIFIER": EXT_BUNDLE_ID,
    "PRODUCT_NAME": "$(TARGET_NAME)",
    "SKIP_INSTALL": "YES",
    "SWIFT_VERSION": "5.0",
    "TARGETED_DEVICE_FAMILY": "1,2",
}

test_cfg = {
    "BUNDLE_LOADER": "$(TEST_HOST)",
    "CODE_SIGN_STYLE": "Automatic",
    "CURRENT_PROJECT_VERSION": 1,
    "GENERATE_INFOPLIST_FILE": "YES",
    "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
    "MARKETING_VERSION": "0.1.0",
    "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE_ID + ".Tests",
    "PRODUCT_NAME": "$(TARGET_NAME)",
    "SWIFT_VERSION": "5.0",
    "TEST_HOST": "$(BUILT_PRODUCTS_DIR)/XiangqiAI.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/XiangqiAI",
    "TEST_TARGET_NAME": "XiangqiAI",
}

configs = [
    ("project_debug", "Debug", proj_common_debug, "project"),
    ("project_release", "Release", proj_common_release, "project"),
    ("app_debug", "Debug", {**app_cfg}, "app"),
    ("app_release", "Release", {**app_cfg}, "app"),
    ("ext_debug", "Debug", {**ext_cfg}, "ext"),
    ("ext_release", "Release", {**ext_cfg}, "ext"),
    ("test_debug", "Debug", {**test_cfg}, "test"),
    ("test_release", "Release", {**test_cfg}, "test"),
]

cfg_lists = {"project": uid("cfglist", "project"), "app": uid("cfglist", "app"),
             "ext": uid("cfglist", "ext"), "test": uid("cfglist", "test")}
cfg_members = {k: [] for k in cfg_lists}
for key, name, settings, group in configs:
    cu = uid("cfg", key)
    cfg_members[group].append((cu, name))
    merged = dict(settings)
    if group == "project":
        merged.setdefault("IPHONEOS_DEPLOYMENT_TARGET", "17.0")
        merged["SWIFT_VERSION"] = "5.0"
        merged["HEADER_SEARCH_PATHS"] = ["$(SRCROOT)/App/Engine", "$(SRCROOT)/Vendor/Pikafish/src/**"]
    sections["XCBuildConfiguration"].append(
        f"\t\t{cu} /* {name} */ = {{\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = "
        + dict_block(merged, 3) + ";\n\t\t\tname = " + name + ";\n\t\t};"
    )

sections["XCConfigurationList"] = []
for group, label in [("project", "PBXProject"), ("app", "PBXNativeTarget"),
                     ("ext", "PBXNativeTarget"), ("test", "PBXNativeTarget")]:
    members = ",\n".join(f"\t\t\t\t{cu} /* {n} */" for cu, n in cfg_members[group])
    sections["XCConfigurationList"].append(
        f"\t\t{cfg_lists[group]} /* Build configuration list for {label} */ = {{\n\t\t\tisa = XCConfigurationList;\n"
        f"\t\t\tbuildConfigurations = (\n{members},\n\t\t\t);\n\t\t\tdefaultConfigurationIsVisible = 0;\n\t\t\tdefaultConfigurationName = Release;\n\t\t}};"
    )

order = [
    "PBXBuildFile", "PBXContainerItemProxy", "PBXCopyFilesBuildPhase", "PBXFileReference",
    "PBXFrameworksBuildPhase", "PBXGroup", "PBXNativeTarget", "PBXProject", "PBXResourcesBuildPhase",
    "PBXSourcesBuildPhase", "PBXTargetDependency", "XCBuildConfiguration", "XCConfigurationList"
]

out = [
    "// !$*UTF8*$!",
    "{",
    "\tarchiveVersion = 1;",
    "\tclasses = {\n\t};",
    "\tobjectVersion = 56;",
    "\tobjects = {",
]
for sec in order:
    if sections[sec]:
        out.append(f"\n/* Begin {sec} section */")
        out.extend(sections[sec])
        out.append(f"/* End {sec} section */")
out.extend([
    "\t};",
    f"\trootObject = {uid('project')} /* Project object */;",
    "}",
    "",
])

PROJ_DIR.mkdir(parents=True, exist_ok=True)
(PROJ_DIR / "project.pbxproj").write_text("\n".join(out), encoding="utf-8")

scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2700" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES" buildArchitectures="Automatic">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
            <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{APP_TARGET_UID}" BuildableName="XiangqiAI.app" BlueprintName="XiangqiAI" ReferencedContainer="container:XiangqiAI.xcodeproj"/>
         </BuildActionEntry>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
            <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{EXT_TARGET_UID}" BuildableName="XiangqiBroadcast.appex" BlueprintName="XiangqiBroadcast" ReferencedContainer="container:XiangqiAI.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
      <Testables>
         <TestableReference skipped="NO">
            <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{TEST_TARGET_UID}" BuildableName="XiangqiAITests.xctest" BlueprintName="XiangqiAITests" ReferencedContainer="container:XiangqiAI.xcodeproj"/>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{APP_TARGET_UID}" BuildableName="XiangqiAI.app" BlueprintName="XiangqiAI" ReferencedContainer="container:XiangqiAI.xcodeproj"/>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{APP_TARGET_UID}" BuildableName="XiangqiAI.app" BlueprintName="XiangqiAI" ReferencedContainer="container:XiangqiAI.xcodeproj"/>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration="Debug"/>
   <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
"""
SCHEME_DIR.mkdir(parents=True, exist_ok=True)
(SCHEME_DIR / "XiangqiAI.xcscheme").write_text(scheme, encoding="utf-8")
print(f"Generated XiangqiAI.xcodeproj ({len(app_sources)} app files, {len(ext_sources)} ext files, {len(test_sources)} test files)")
