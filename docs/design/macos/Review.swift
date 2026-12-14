// 仅用于离线绘制 macOS 设计评审图。没有应用入口、权限请求、屏幕采集或交互逻辑。
import SwiftUI

private extension Color {
    init(_ hex: Int) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

private let swatches = [0xFF3B40, 0xFF8B21, 0xFFCC19, 0x33AB61, 0x297AFF, 0xA25AE9, 0xFFFFFF, 0x151515]
private let tools = ["square", "arrow.up.right", "scribble", "textformat", "mosaic", "1.circle",
                     "chevron.down.2", "eyedropper", "arrow.uturn.backward", "pin", "square.and.arrow.down",
                     "square.on.square", "xmark"]
private let labels = ["矩形", "箭头", "画笔", "文字", "马赛克", "编号", "长截图", "取色"]

// 专为本稿绘制的示例底图。两个主题共享同一幅画，方便对照选区原色和贴图。
private struct Landscape: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 640, y: size.height / 420)
            func paint(_ path: Path, _ color: Int) { ctx.fill(path, with: .color(Color(color))) }
            let sky = Gradient(colors: [Color(0x95C4CD), Color(0xFFE0AC), Color(0xF5B074)])
            ctx.fill(Path(CGRect(x: 0, y: 0, width: 640, height: 420)),
                     with: .linearGradient(sky, startPoint: .zero, endPoint: CGPoint(x: 0, y: 320)))
            paint(Path(ellipseIn: CGRect(x: 412, y: 84, width: 78, height: 78)), 0xFFF5C9)
            for i in 0..<4 {
                let x = [155.0, 181, 202, 237][i], y = [108.0, 100, 118, 95][i]
                var bird = Path()
                bird.move(to: CGPoint(x: x, y: y))
                bird.addQuadCurve(to: CGPoint(x: x + 8, y: y + 4), control: CGPoint(x: x + 5, y: y))
                bird.addQuadCurve(to: CGPoint(x: x + 16, y: y - 2), control: CGPoint(x: x + 11, y: y - 1))
                ctx.stroke(bird, with: .color(Color(0x335958)), lineWidth: 1.4)
            }
            func ridge(_ heights: [Double], _ color: Int, forest: Bool = false) {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: 420))
                for i in 0...640 {
                    let x = Double(i), t = x / 640 * Double(heights.count - 1)
                    let n = min(Int(t), heights.count - 2)
                    let waviness = sin(x / 12) * 2 + sin(x / 4) + sin(x * 2) * 0.6
                    let y = heights[n] + (heights[n + 1] - heights[n]) * (t - Double(n)) + waviness
                    p.addLine(to: CGPoint(x: x, y: y))
                    if forest && i % 5 == 0 {
                        let h = 5 + 17 * pow(sin(x * 2.63), 2)
                        for layer in 0...2 {
                            let b = y + 2 - h * Double(layer) * 0.25
                            let w = h * (0.26 - 0.05 * Double(layer))
                            var tree = Path()
                            tree.move(to: CGPoint(x: x - w, y: b))
                            tree.addLine(to: CGPoint(x: x, y: b - h * 0.62))
                            tree.addLine(to: CGPoint(x: x + w, y: b))
                            paint(tree, color)
                        }
                    }
                }
                p.addLine(to: CGPoint(x: 640, y: 420))
                paint(p, color)
            }
            ridge([140, 117, 153, 147, 160, 130, 112, 142, 127, 154, 148, 138, 150, 119, 101], 0xA3B1A4)
            ridge([123, 153, 139, 172, 151, 177, 159, 143, 158, 171, 158, 125, 142], 0x7F9D91)
            ridge([108, 128, 147, 166, 193, 186, 191, 165, 159, 131, 115], 0x4F8079)
            ridge([124, 156, 182, 213, 226, 206, 190, 177, 142], 0x2D6562, forest: true)
            ridge([164, 189, 218, 241, 235, 216, 202, 171], 0x18484A, forest: true)
            ridge([197, 233, 265, 255, 232, 206], 0x103637, forest: true)
        }
    }
}

private struct Sheet: View {
    let dark: Bool
    var ink: Color { dark ? Color(0xF5F5F3) : Color(0x1D2422) }
    var secondary: Color { dark ? Color(0xB1BAB7) : Color(0x57625E) }
    var pine: Color { dark ? Color(0xA0CEBB) : Color(0x365F56) }
    var panel: Color { dark ? Color(0x303331) : Color(0xFCFCFB) }
    var hairline: Color { ink.opacity(0.13) }
    var floating: Color { dark ? Color(0x202422).opacity(0.96) : Color(0xFCFCFA).opacity(0.96) }
    var shown: [Int] { dark ? Array(0..<13) : [0, 1, 2, 3, 8, 9, 10, 11, 12] }

    func symbol(_ i: Int, _ size: CGFloat) -> some View {
        Group {
            if i == 3 {
                Text(verbatim: "T").font(.system(size: size + 2, weight: .medium, design: .serif))
            } else if i == 4 {
                Grid(horizontalSpacing: 1, verticalSpacing: 1) {
                    ForEach(0..<3) { y in
                        GridRow {
                            ForEach(0..<3) { x in
                                Rectangle().opacity((x + y) % 2 == 0 ? 1 : 0.43)
                                    .frame(width: size / 4, height: size / 4)
                            }
                        }
                    }
                }
            } else {
                Image(systemName: tools[i]).font(.system(size: size, weight: .medium))
            }
        }
    }

    func strip(preview: Bool) -> some View {
        HStack(spacing: preview ? 2 : 3) {
            ForEach(shown, id: \.self) { i in
                if i == (dark ? 6 : 8) || i == 9 || i == 12 {
                    Rectangle().fill(hairline).frame(width: 1, height: 17).padding(.horizontal, 4)
                }
                let active = !preview && i == 1
                symbol(i, preview ? 14 : 16)
                    .foregroundStyle(active ? pine : ink.opacity(preview && i == 8 ? 0.3 : 1))
                    .frame(width: preview ? 28 : 35, height: preview ? 26 : 33)
                    .background(active ? pine.opacity(0.17) : .clear, in: .capsule)
            }
        }
        .padding(.horizontal, preview ? 7 : 8).padding(.vertical, 5)
        .background(preview ? ink.opacity(0.05) : floating, in: .capsule)
        .overlay(Capsule().stroke(preview ? hairline : .white.opacity(0.32), lineWidth: 0.7))
    }

    var palette: some View {
        HStack(spacing: 9) {
            ForEach(swatches, id: \.self) { hex in
                Circle().fill(Color(hex)).frame(width: 15, height: 15)
                    .overlay(Circle().stroke(hairline, lineWidth: 0.6))
                    .overlay(Circle().inset(by: -2.5).stroke(hex == swatches[0] ? pine : .clear, lineWidth: 1.5))
            }
        }
    }

    var parameters: some View {
        HStack(spacing: 15) {
            palette
            Rectangle().fill(hairline).frame(width: 1, height: 16)
            Text("线宽")
            slider(2.0 / 63).frame(width: 86)
            Text("3 px").monospacedDigit().padding(.vertical, 3).padding(.horizontal, 8)
                .background(ink.opacity(0.065), in: .rect(cornerRadius: 6))
        }
        .font(.system(size: 12)).padding(.horizontal, 17).frame(height: 36)
        .background(floating, in: .capsule).overlay(Capsule().stroke(.white.opacity(0.3), lineWidth: 0.7))
    }

    // ImageRenderer 不能绘制由 AppKit 托管的开关。下列控件仅示意静态状态。
    var toggle: some View {
        Capsule().fill(pine).frame(width: 34, height: 20)
            .overlay(alignment: .trailing) {
                Capsule().fill(.white).frame(width: 18, height: 15).padding(.trailing, 2.5)
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
            }
    }

    func slider(_ value: Double) -> some View {
        Slider(value: .constant(value)).tint(pine).controlSize(.small).frame(height: 18)
    }

    func group<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(panel, in: .rect(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(hairline, lineWidth: 0.6))
    }
    var rule: some View { Rectangle().fill(hairline).frame(height: 0.5) }

    var tabs: some View {
        let names = ["通用", "快捷键", "截图", "贴图", "外观", "关于"]
        let icons = ["gearshape", "keyboard", "crop", "pin", "circle.lefthalf.filled", "info.circle"]
        return VStack(spacing: 2) {
            ZStack {
                HStack(spacing: 8) {
                    ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { color in
                        Circle().fill(Color(color)).frame(width: 12, height: 12)
                            .overlay(Circle().stroke(.black.opacity(0.1), lineWidth: 0.6))
                    }
                    Spacer()
                }.padding(.horizontal, 19)
                Text("截图").font(.system(size: 14, weight: .semibold))
            }.frame(height: 37)
            HStack(spacing: 8) {
                ForEach(0..<6) { i in
                    VStack(spacing: 3) {
                        Image(systemName: icons[i]).font(.system(size: 20)).frame(height: 24)
                        Text(names[i]).font(.system(size: 12, weight: i == 2 ? .medium : .regular))
                    }
                    .foregroundStyle(i == 2 ? pine : ink.opacity(0.8))
                    .frame(width: 64, height: 54)
                    .background(i == 2 ? pine.opacity(0.14) : .clear, in: .rect(cornerRadius: 13))
                }
            }.padding(.bottom, 9)
            rule
        }
    }

    var style: some View {
        let names = ["矩形线宽", "箭头线宽", "画笔线宽", "文字字号"]
        return group {
            HStack { Text("标注颜色"); Spacer(); palette.padding(.trailing, 3) }.frame(height: 38)
            rule
            ForEach(0..<4) { i in
                HStack(spacing: 18) {
                    Text(names[i]).frame(width: 112, alignment: .leading)
                    slider(i == 3 ? 16.0 / 248 : 2.0 / 63)
                    Text(i == 3 ? "24 px" : "3 px").monospacedDigit()
                        .foregroundStyle(secondary).frame(width: 48, alignment: .trailing)
                }.frame(height: 31)
            }
        }
    }

    var output: some View {
        group {
            HStack {
                Text("默认保存格式")
                Spacer()
                HStack(spacing: 0) {
                    ForEach(["PNG", "JPEG"], id: \.self) { format in
                        Text(format).font(.system(size: 12, weight: .medium)).frame(width: 65, height: 22)
                            .background(format == "PNG" ? panel : .clear, in: .capsule)
                            .shadow(color: .black.opacity(0.09), radius: 1, y: 1)
                    }
                }.padding(2).background(ink.opacity(0.09), in: .capsule)
            }.frame(height: 38)
            rule
            HStack(spacing: 18) {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2).fill(pine).frame(width: 30, height: 20)
                        .padding(4).background(ink.opacity(0.09), in: .rect(cornerRadius: 4))
                    Text("圆角")
                }.frame(width: 112, alignment: .leading)
                slider(0)
                Text("无").foregroundStyle(secondary).frame(width: 48, alignment: .trailing)
            }.frame(height: 45)
        }
    }

    func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .semibold)).padding(.leading, 4)
    }

    var window: some View {
        VStack(spacing: 0) {
            tabs
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    heading("工具条")
                    group {
                        HStack {
                            Spacer()
                            strip(preview: true)
                            Spacer()
                            Image(systemName: dark ? "chevron.down" : "chevron.right")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(secondary)
                        }.frame(height: 49)
                        if dark {
                            ForEach(0..<8) { i in
                                rule
                                HStack(spacing: 12) {
                                    symbol(i, 15).frame(width: 20).foregroundStyle(pine)
                                    Text(labels[i])
                                    Spacer()
                                    toggle
                                }.frame(height: 42)
                            }
                        }
                        rule
                        HStack { Text("显示操作提示"); Spacer(); toggle }.frame(height: 35)
                    }
                }
                if !dark {
                    VStack(alignment: .leading, spacing: 6) {
                        heading("样式调整")
                        style
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        heading("保存与圆角")
                        output
                    }
                }
            }.padding(.horizontal, 26).padding(.top, 18)
                .overlay(alignment: .topTrailing) {
                    if dark {
                        Capsule().fill(secondary.opacity(0.48)).frame(width: 5, height: 178)
                            .padding(.top, 12).padding(.trailing, 5)
                    }
                }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle").foregroundStyle(pine)
                Text("已保存").foregroundStyle(secondary)
                Spacer()
                if !dark {
                    Text("恢复截图默认设置…").padding(.horizontal, 12).frame(height: 25)
                        .background(panel, in: .capsule)
                        .overlay(Capsule().stroke(hairline, lineWidth: 0.6))
                }
            }.font(.system(size: 12)).padding(.horizontal, 28).frame(height: 54)
        }
        .frame(width: 554, height: 662)
        .background(dark ? Color(0x222523) : Color(0xF2F3F1), in: .rect(cornerRadius: 23))
        .overlay(RoundedRectangle(cornerRadius: 23).stroke(.white.opacity(0.32), lineWidth: 1))
        .compositingGroup().shadow(color: .black.opacity(dark ? 0.34 : 0.16), radius: 18, y: 10)
    }

    var marked: some View {
        ZStack {
            Landscape().frame(width: 640, height: 420).offset(y: 62)
                .frame(width: 524, height: 184).clipped()
            Path { p in
                p.move(to: CGPoint(x: 309, y: 125))
                p.addLine(to: CGPoint(x: 376, y: 66))
            }.stroke(Color(swatches[0]), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            Path { p in
                p.move(to: CGPoint(x: 388, y: 55))
                p.addLine(to: CGPoint(x: 378, y: 70))
                p.addLine(to: CGPoint(x: 372, y: 63))
                p.closeSubpath()
            }.fill(Color(swatches[0]))
        }.frame(width: 524, height: 184).clipped()
    }

    var selection: some View {
        ZStack(alignment: .topLeading) {
            Landscape()
            Color.black.opacity(0.46)
            marked.offset(x: 58, y: 56)
            ZStack {
                Rectangle().stroke(.white.opacity(0.8), lineWidth: 3)
                Rectangle().stroke(pine, lineWidth: 1.5)
                ForEach([0, 1, 2, 3, 5, 6, 7, 8], id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1.8).fill(panel)
                        .overlay(RoundedRectangle(cornerRadius: 1.8).stroke(pine, lineWidth: 1.3))
                        .frame(width: 8, height: 8)
                        .offset(x: CGFloat(i % 3 - 1) * 262, y: CGFloat(i / 3 - 1) * 92)
                }
            }.frame(width: 524, height: 184).offset(x: 58, y: 56)
            Text("1048 × 368 px").monospacedDigit().font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 9).frame(height: 23).background(floating, in: .capsule)
                .offset(x: 56, y: 21)
            VStack(spacing: 7) {
                strip(preview: false)
                parameters
            }.frame(width: 640).offset(y: 254).compositingGroup()
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
            HStack(spacing: 16) {
                Text("↩  复制")
                Text("⌘S  保存")
                Text("⇧⌘P  贴图")
                Text("esc  取消")
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                .offset(x: 24, y: 382)
        }.frame(width: 640, height: 420).clipShape(.rect(cornerRadius: 23))
    }

    var pin: some View {
        ZStack(alignment: .topTrailing) {
            marked.scaleEffect(0.64).frame(width: 335.36, height: 117.76)
            HStack(spacing: 1) {
                ForEach([11, 10, 12], id: \.self) { i in
                    symbol(i, 13).frame(width: 28, height: 26)
                }
            }.padding(3).background(floating, in: .capsule).padding(7)
        }.clipShape(.rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.5), lineWidth: 1))
            .shadow(color: .black.opacity(0.2), radius: 10, y: 6)
    }

    var menu: some View {
        let rows = ["开始截图", "关闭全部贴图", "设置…", "退出 kiki"]
        let shortcuts = ["⌃⌘A", "", "⌘,", "⌘Q"]
        return VStack(alignment: .leading, spacing: 2) {
            Image(systemName: "pawprint.fill").font(.system(size: 15))
                .frame(width: 34, height: 25).background(ink.opacity(0.12), in: .rect(cornerRadius: 6))
                .padding(.leading, 16)
            VStack(spacing: 0) {
                ForEach(0..<4) { i in
                    if i >= 2 { rule.padding(.horizontal, 9).padding(.vertical, 4) }
                    HStack {
                        Text(rows[i])
                        Spacer()
                        Text(shortcuts[i]).foregroundStyle(secondary)
                    }.padding(.horizontal, 11).frame(height: 24)
                }
            }.padding(6).frame(width: 220).background(floating, in: .rect(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(hairline, lineWidth: 0.7))
                .shadow(color: .black.opacity(0.13), radius: 9, y: 5)
        }
    }

    var body: some View {
        VStack(spacing: 24) {
            HStack(spacing: 14) {
                Image(systemName: "pawprint.fill").font(.system(size: 25)).foregroundStyle(Color(0xFAF9F6))
                    .frame(width: 48, height: 48).background(Color(0x365F56), in: .rect(cornerRadius: 13))
                Text("kiki").font(.system(size: 31, weight: .bold, design: .rounded))
                Text("for macOS").font(.system(size: 27, weight: .regular))
                    .foregroundStyle(secondary).offset(x: -5, y: 1)
                Spacer()
                Text(dark ? "深色外观   /   全部工具" : "浅色外观   /   默认工具")
                    .font(.system(size: 16, weight: .medium))
            }
            HStack(spacing: 34) {
                window
                VStack(spacing: 19) {
                    selection
                    HStack(spacing: 30) {
                        VStack(alignment: .leading, spacing: 9) {
                            heading("菜单栏")
                            menu
                        }
                        VStack(alignment: .leading, spacing: 9) {
                            heading("置顶贴图")
                            pin.frame(height: 154)
                        }
                    }.frame(width: 640, height: 223)
                        .background(pine.opacity(dark ? 0.10 : 0.085), in: .rect(cornerRadius: 23))
                }
            }
            HStack {
                Text("SwiftUI  界面评审稿").fontWeight(.medium)
                Spacer()
                Text(dark ? "02   /   02" : "01   /   02").monospacedDigit()
            }.foregroundStyle(secondary)
        }
        .font(.system(size: 13))
        .foregroundStyle(ink)
        .padding(.horizontal, 48).padding(.top, 34).padding(.bottom, 24)
        .background(dark ? Color(0x151917) : Color(0xE6EDE9))
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.displayScale, 2)
    }
}

@main
struct Review {
    @MainActor static func main() throws {
        for dark in [false, true] {
            let renderer = ImageRenderer(content: Sheet(dark: dark))
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: URL(fileURLWithPath: dark ? "dark.png" : "light.png"))
        }
    }
}
