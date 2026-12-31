import PhotosUI
import ReplayKit
import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var model: AppViewModel

    var body: some View {
        TabView {
            LiveAssistantView()
                .tabItem { Label("实时助手", systemImage: "bolt.circle.fill") }
            BoardEditorView()
                .tabItem { Label("校对/训练", systemImage: "slider.horizontal.3") }
            CalibrationView()
                .tabItem { Label("棋盘校准", systemImage: "crop") }
        }
    }
}

struct LiveAssistantView: View {
    @EnvironmentObject var model: AppViewModel
    @EnvironmentObject var engine: EngineController
    @EnvironmentObject var pip: PictureInPicturePresenter
    @State private var photoItem: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    statusBanner

                    // Hero best-move card
                    VStack(spacing: 8) {
                        HStack {
                            Label("当前正招", systemImage: "target")
                                .font(.headline)
                                .foregroundColor(.secondary)
                            Spacer()
                            if engine.isThinking {
                                ProgressView().controlSize(.small)
                            }
                        }
                        Text(engine.bestNotation.isEmpty ? "等待局面" : engine.bestNotation)
                            .font(.system(size: 44, weight: .heavy, design: .rounded))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack {
                            Text(engine.scoreText)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.green)
                            Spacer()
                            Text(engine.bestUci)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        if !engine.bestPvText.isEmpty {
                            Text("后续参考：" + engine.bestPvText)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemGroupedBackground)))

                    // Main controls
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                if model.isLiveCapturing { model.stopLiveCapture() }
                                else { model.startLiveCapture() }
                            } label: {
                                Label(model.isLiveCapturing ? "停止实时屏幕流" : "开启实时屏幕识别",
                                      systemImage: model.isLiveCapturing ? "stop.circle.fill" : "record.circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(model.isLiveCapturing ? .red : .blue)

                            Button("悬浮卡 (PiP)") {
                                model.toggleFloatingCard()
                            }
                            .buttonStyle(.bordered)
                        }

                        HStack(spacing: 10) {
                            PhotosPicker(selection: $photoItem, matching: .images) {
                                Label("导入截图分析", systemImage: "photo.on.rectangle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)

                            Button("立即分析") {
                                model.runAnalysis()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                        }

                        Button("加载演示中局测试") { model.loadDemoPosition() }
                            .font(.footnote)
                            .buttonStyle(.plain)

                        ReplayKitSectionView()
                    }

                    // Side-to-move selector
                    VStack(alignment: .leading, spacing: 6) {
                        Text("轮到谁走（若自动判断与棋局不符请手动点一下）")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Picker("行棋方", selection: $model.sideToMove) {
                            ForEach(Side.allCases, id: \.self) { side in
                                Text(side.label).tag(side)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: model.sideToMove) { _, _ in model.speaker.resetLastSpoken() }
                    }

                    // Candidate alternatives
                    if engine.candidates.count > 1 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("候选着法对比").font(.headline)
                            ForEach(engine.candidates) { item in
                                HStack {
                                    Text(item.notation).font(.headline)
                                    Text(item.uciMove).font(.caption.monospaced()).foregroundColor(.secondary)
                                    Spacer()
                                    VStack(alignment: .trailing) {
                                        Text(item.scoreText).font(.caption.weight(.medium))
                                        Text("深度 \(item.depth)").font(.caption2).foregroundColor(.secondary)
                                    }
                                }
                                .padding(.vertical, 3)
                                if item.id != engine.candidates.last?.id { Divider() }
                            }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemGroupedBackground)))
                    }

                    BoardView(
                        board: model.board,
                        blackAtBottom: model.calibration.blackAtBottom,
                        bestSegment: model.bestSegment,
                        uncertainIndices: model.uncertainIndices
                    )
                    .frame(maxHeight: 430)

                    VStack(spacing: 8) {
                        Toggle("识别稳定后自动计算正招", isOn: $model.autoAnalyze)
                        Toggle("语音播报正招（默认关，悬浮窗为主）", isOn: $model.voiceEnabled)
                        Toggle("后台时发送正招横幅通知", isOn: $model.notificationEnabled)
                        HStack {
                            Text("单次思考 \(String(format: "%.1f", model.movetimeMs / 1000.0)) 秒")
                                .font(.caption)
                            Slider(value: $model.movetimeMs, in: 300...3000, step: 100)
                        }
                    }
                    .font(.subheadline)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemGroupedBackground)))

                    Text("提示：iPhone 不能像安卓那样随意在其他 App 上画悬浮框。实时分析时推荐开启“悬浮卡 (PiP)”看小窗，或直接听语音播报。请把 PiP 小窗拖到棋盘区域之外，避免小窗挡住棋子。请仅用于复盘、单机练习或研究，不要在联机对局中作弊。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("象棋 AI 实时分析")
            .onChange(of: photoItem) { _, newItem in
                Task {
                    if let data = try? await newItem?.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        model.importScreenshot(image)
                    }
                    photoItem = nil
                }
            }
        }
    }

    private var statusBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.statusMessage).font(.subheadline.weight(.medium))
            Text(engine.engineStatus).font(.caption).foregroundColor(.secondary)
            if !model.recognitionInfo.isEmpty {
                Text(model.recognitionInfo).font(.caption2).foregroundColor(.secondary)
            }
            if !pip.statusMessage.isEmpty {
                Text(pip.statusMessage).font(.caption2).foregroundColor(.blue)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))
    }
}


/// iOS 12+ (including iOS 18) cross-app screen capture via ReplayKit Broadcast Upload Extension.
struct ReplayKitSectionView: View {
    @EnvironmentObject var model: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "rectangle.on.rectangle.angled")
                    .foregroundColor(.orange)
                Text("跨 App 实时读屏（适配 iOS 18）")
                    .font(.headline)
                Spacer()
                if model.isReplayKitActive {
                    Circle().fill(Color.green).frame(width: 8, height: 8)
                    Text("接收中").font(.caption).foregroundColor(.green)
                }
            }

            Text(model.replayKitStatus)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.isReplayKitActive {
                BroadcastPickerButton()
                    .frame(height: 48)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(.tertiarySystemGroupedBackground)))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.5), lineWidth: 1))

                Button("停止实时读屏与悬浮窗", role: .destructive) {
                    model.stopReplayKitMode()
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity)
            } else {
                Button {
                    model.startReplayKitMode()
                } label: {
                    Label("一键开启实时读屏（悬浮窗报招）", systemImage: "rectangle.on.rectangle.angled")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }

            Text("用法：点击后悬浮窗立即出现，系统直播面板自动弹出 → 选「象棋AI读屏」→ 点「开始直播」→ 直接切去象棋 App 下棋，悬浮窗实时显示正招。悬浮窗可双指捏合缩放、拖到棋盘外。第一次使用：开播后切回助手 →「棋盘校准」点「抓取当前屏幕帧」对齐青点 → 到「校对/训练」修正错字训练皮肤。")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemGroupedBackground)))
    }
}

struct BroadcastPickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 260, height: 48))
        if let bundleID = Bundle.main.bundleIdentifier {
            picker.preferredExtension = bundleID + ".broadcast"
        }
        picker.showsMicrophoneButton = false
        picker.backgroundColor = .clear
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
