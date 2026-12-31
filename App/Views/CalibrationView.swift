import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct CalibrationView: View {
    @EnvironmentObject var model: AppViewModel
    @State private var showFileImporter = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("全自动校准（默认开启）").font(.headline)
                        Text("开启读屏后，助手会从画面自动检测棋盘 9×10 交叉点、棋子圆盘与红黑朝向（适配 JJ象棋 等皮肤），无需手动拖动滑块，直接下棋即可。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Text(model.autoCalibrationStatus)
                            .font(.caption)
                            .foregroundColor(.blue)
                        Toggle("自动校准棋盘与朝向", isOn: $model.autoCalibrationEnabled)
                            .font(.subheadline)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))

                    Text("以下滑块仅作备用：若极少数特殊皮肤自动识别不准确，可抓取/导入截图后手动微调。")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    HStack {
                        Button("抓取当前屏幕帧") { model.captureCalibrationSnapshot() }
                            .buttonStyle(.borderedProminent)
                        Button("导入图片文件") { showFileImporter = true }
                            .buttonStyle(.bordered)
                    }

                    if let shot = model.lastScreenshot {
                        let ratio = shot.size.width / max(1, shot.size.height)
                        ZStack {
                            Image(uiImage: shot)
                                .resizable()
                                .scaledToFit()
                            CalibrationOverlay(calibration: model.calibration)
                        }
                        .aspectRatio(ratio, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.blue.opacity(0.3)))

                        Text("绿框为棋盘外圈交叉点，青点为 90 个采样中心。")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } else {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(.secondarySystemGroupedBackground))
                            .frame(height: 200)
                            .overlay(Text("暂无屏幕截图，可先导入一张截图或在实时采集中抓取").foregroundColor(.secondary))
                    }

                    VStack(spacing: 10) {
                        sliderRow(title: "左边界 X", value: $model.calibration.minX, range: 0.0...0.45)
                        sliderRow(title: "右边界 X", value: $model.calibration.maxX, range: 0.55...1.0)
                        sliderRow(title: "上边界 Y", value: $model.calibration.minY, range: 0.0...0.45)
                        sliderRow(title: "下边界 Y", value: $model.calibration.maxY, range: 0.55...1.0)

                        Button("重置默认校准框") {
                            model.calibration = BoardCalibration()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))

                    HStack {
                        Toggle("黑方在屏幕下方（棋盘旋转 180°）", isOn: $model.calibration.blackAtBottom)
                    }
                    .font(.subheadline)

                    Button("用当前校准重新识别截图", action: model.recognizeCurrentSnapshot)
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)

                    Text("小贴士：棋盘框对齐后，若某款棋软首次识别棋子仍有个别字认错，到“校对/训练”页点格子改正 1～2 轮，软件会自动记住这款棋软的皮肤字体，之后同类局面基本秒认。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("棋盘框校准")
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                        model.importScreenshot(image)
                    }
                }
            }
        }
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).font(.caption).frame(width: 72, alignment: .leading)
            Slider(value: value, in: range, step: 0.002)
            Text(String(format: "%.3f", value.wrappedValue))
                .font(.caption2.monospaced())
                .frame(width: 46, alignment: .trailing)
        }
    }
}

private struct CalibrationOverlay: View {
    let calibration: BoardCalibration

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, _ in
                let size = geo.size
                for row in 0...9 {
                    var path = Path()
                    path.move(to: calibration.point(col: 0, row: row, in: size))
                    path.addLine(to: calibration.point(col: 8, row: row, in: size))
                    ctx.stroke(path, with: .color(.green.opacity(0.85)), lineWidth: 1.2)
                }
                for col in 0...8 {
                    var path = Path()
                    path.move(to: calibration.point(col: col, row: 0, in: size))
                    path.addLine(to: calibration.point(col: col, row: 9, in: size))
                    ctx.stroke(path, with: .color(.green.opacity(0.85)), lineWidth: 1.2)
                }
                for row in 0...9 {
                    for col in 0...8 {
                        let p = calibration.point(col: col, row: row, in: size)
                        let dot = CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)
                        ctx.fill(Path(ellipseIn: dot), with: .color(.cyan))
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}
