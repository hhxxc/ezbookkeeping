import SwiftUI
import Combine

/// 语音记账：按住麦克风说话、松开结束 → 实时上屏文字（松开后可手改）→ 点「解析成账单」提交
/// 调后端 parse_text.json；解析成功关本页，结果交给 AIReceiptView 的确认/落库流程。
@MainActor
final class AIVoiceViewModel: ObservableObject {
    @ObservedObject var transcriber = VoiceTranscriber()
    @Published var isParsing = false
    @Published var error: String?
    /// 手动编辑后的文字（编辑时以手动为准；再次按住说话时会把已编辑文字作为基底追加）
    @Published var manualText: String?

    private var cancellables: Set<AnyCancellable> = []

    init() {
        // 嵌套 ObservableObject 不会自动驱动视图刷新：把 transcriber 的变更转发出去
        transcriber.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// 录音中/收尾中实时上屏转写；完全结束后以手动编辑为优先
    var displayText: String {
        if transcriber.isRecording || transcriber.isFinalizing { return transcriber.transcript }
        if let manual = manualText, !manual.isEmpty { return manual }
        return transcriber.transcript
    }

    var hasText: Bool { !displayText.isEmpty }

    /// 按住麦克风开始录音（已编辑/已识别的文字作为本次追加的基底）
    func beginHold() {
        error = nil
        transcriber.start(base: displayText)
        // 转写期间以 transcriber.transcript 为准（含基底），避免编辑框与实时上屏互相打架
        manualText = nil
    }

    /// 松开麦克风结束录音（不自动解析，等用户确认/修改后手动提交）
    func endHold() {
        transcriber.stop()
    }

    /// 清空重说
    func clearText() {
        transcriber.transcript = ""
        manualText = nil
        error = nil
    }

    /// 提交解析（提交按钮触发）
    func parseIfNeeded() async {
        guard hasText, !isParsing, !transcriber.isRecording, !transcriber.isFinalizing else { return }
        isParsing = true
        error = nil
        do {
            let results = try await TransactionTextParser.parse(displayText)
            isParsing = false
            if results.isEmpty {
                error = "没有从这句话里解析出交易信息，试试说清楚金额，例如「午餐花了32块」"
                return
            }
            onParsed?(results)
        } catch {
            isParsing = false
            if let urlError = error as? URLError, urlError.code == .timedOut {
                self.error = "解析超时了（模型响应慢或网络不稳），点「解析成账单」重试一次"
            } else {
                self.error = (error as? APIError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// 解析成功回调（流程层接管：关本页 → 进结果确认页）
    var onParsed: (([ReceiptRecognizer.Recognized]) -> Void)?
}

/// 语音记账流程状态：语音页解析成功 → 关语音页 → 进结果确认页（复用识图页）
@MainActor
final class AIVoiceFlow: ObservableObject {
    @Published var showVoice = false
    @Published var showResults = false
    private(set) var parsedResults: [ReceiptRecognizer.Recognized] = []

    func start() {
        parsedResults = []
        showVoice = true
    }

    func handleParsed(_ results: [ReceiptRecognizer.Recognized]) {
        parsedResults = results
        showVoice = false
        // iOS 15：上一个 sheet 收起动画没走完就 present 下一个会静默失败，稍等再进
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            self?.showResults = true
        }
    }

    /// 收起结果确认页（页面内关闭动作驱动，只走这一条路径）
    func finishResults() {
        showResults = false
    }
}

/// 两个入口（首页语音卡 / 加号长按菜单）共用的 sheet 组合：
/// 第一层 = 语音页，第二层 = 结果确认页（识图页复用）
struct AIVoiceFlowModifier: ViewModifier {
    @ObservedObject var flow: AIVoiceFlow
    /// 结果确认页关闭后的回调（首页刷新等）
    var onResultsDismiss: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $flow.showVoice) {
                AIVoiceView { results in flow.handleParsed(results) }
            }
            .sheet(isPresented: $flow.showResults, onDismiss: { onResultsDismiss?() }) {
                // 与识图入口同一关闭路径：先停识别/落库刷新再收 sheet
                AIReceiptView(initialResults: flow.parsedResults,
                              onClose: { flow.finishResults() })
            }
    }
}

struct AIVoiceView: View {
    /// 解析成功回调（非空 = 交给流程层）
    let onParsed: ([ReceiptRecognizer.Recognized]) -> Void
    @StateObject private var vm = AIVoiceViewModel()
    @Environment(\.dismiss) private var dismiss
    /// 键盘是否弹起（= 正在手改转写文字）：编辑时收起麦克风、把提交按钮提到键盘上方。
    /// 用键盘通知而不是 @FocusState：iOS 15 上 TextEditor 的 focused 绑定不可靠
    @State private var isKeyboardVisible = false

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                // 转写文本区：录音中只读实时上屏；松开后变可编辑（识别不准直接改）
                transcriptEditor
                    .padding(.horizontal, 16)

                // 系统语音识别对长数字容易转错（「六千六百零六」可能转成「666￥0」）：
                // 引导用户手改文字 / 逐位念数字，落库前确认页金额也可点击修改
                Text("金额念「零」易被吞掉？可逐位念（如「六六零六」）；识别不准直接改上屏文字，确认页里点金额也能改")
                    .font(.caption2)
                    .foregroundColor(Color(.tertiaryLabel))
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 20)

                if isKeyboardVisible {
                    // 键盘弹起（正在手改文字）：麦克风和状态文案此时用不上，收起它们，
                    // 把提交按钮紧贴文本区下方，保证不被键盘盖住
                    submitButton
                        .padding(.horizontal, 24)

                    if let error = vm.error {
                        Text(error)
                            .font(.footnote)
                            .foregroundColor(Theme.expense)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }

                    Spacer(minLength: 0)
                } else {
                    Spacer()

                    micButton
                        .padding(.bottom, 10)

                    // 提交按钮：文字确认/修改好后手动提交（不再停顿自动解析）
                    submitButton
                        .padding(.horizontal, 24)

                    Text(statusText)
                        .font(.footnote)
                        .foregroundColor(.secondary)

                    if let error = vm.error {
                        Text(error)
                            .font(.footnote)
                            .foregroundColor(Theme.expense)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isKeyboardVisible)
            .padding(.top, 16)
            .padding(.bottom, 16)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            // 键盘不压缩/顶起布局：若让布局避让键盘，sheet 会被顶起把顶部文字区截出屏幕。
            // 改为保持整屏高度、键盘盖住下半部分，同时把「编辑态」内容整体留在上半屏
            // （见上面 isKeyboardVisible 分支）。收起键盘走键盘工具栏的「收起键盘」按钮
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .navigationTitle("语音记账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("返回") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .foregroundColor(Theme.brand)
                }
            }
            .navigationViewStyle(.stack)
        }
        .onAppear {
            vm.onParsed = onParsed
            // 进入即预热语音识别（提前弹授权、建 recognizer），按住说话时零冷启动
            vm.transcriber.prepare()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
        .onDisappear {
            vm.transcriber.stop()
        }
    }

    /// 录音中：只读实时转写；收尾中：等 final 定格；空闲：可编辑（绑定手动编辑，空时显示占位提示）
    private var transcriptEditor: some View {
        ZStack(alignment: .topLeading) {
            if vm.transcriber.isRecording || vm.transcriber.isFinalizing {
                Text(vm.displayText.isEmpty
                     ? (vm.transcriber.isFinalizing ? "正在转写…" : "正在听…")
                     : vm.displayText)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(HomePalette.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, 4)
                    .padding(.top, 8)
                    .padding(.trailing, 26)
            } else {
                TextEditor(text: Binding(
                    get: { vm.manualText ?? vm.transcriber.transcript },
                    set: { vm.manualText = $0 }
                ))
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(HomePalette.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.trailing, 20)

                // 占位提示放在 TextEditor 之上：TextEditor 自带的背景会把 ZStack
                // 底层的文字盖掉（iOS 15 上 appearance 清背景不一定生效），
                // 空文本时上层文字不会挡住任何输入内容
                if !vm.hasText {
                    Text("按住下方麦克风说话；识别不准可直接在此修改")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(Color(.placeholderText))
                        .padding(.leading, 4)
                        .padding(.top, 8)
                        .padding(.trailing, 26)
                        .allowsHitTesting(false)
                }
            }
        }
        // 固定高度：TextEditor 在 VStack 里是弹性的，会和 Spacer 抢空间把框撑到半屏高
        .frame(height: 144)
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(16)
        // 一键清除：清掉识别+手动编辑的全部内容（录音/收尾/解析中不显示，防止误触丢转写）
        .overlay(alignment: .topTrailing) {
            if vm.hasText && !vm.transcriber.isRecording && !vm.transcriber.isFinalizing && !vm.isParsing {
                Button {
                    vm.clearText()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundColor(Color(.tertiaryLabel))
                        .padding(8)
                        .contentShape(Rectangle())
                }
            }
        }
    }

    private var statusText: String {
        if vm.isParsing { return "正在解析…" }
        if vm.transcriber.isFinalizing { return "正在转写…" }
        if vm.transcriber.isRecording { return "正在听…松开结束" }
        if vm.hasText { return "确认或修改文字后点上方按钮提交；按住麦克风可继续补充" }
        return "按住麦克风说话，松开结束"
    }

    /// 按住说话的麦克风按钮：按下开始录音、松开停止（不自动解析）
    private var micButton: some View {
        let active = vm.transcriber.isRecording || vm.transcriber.isFinalizing
        return ZStack {
            // 录音/收尾中的发散光圈：三圈错峰从按钮向外扩散并淡出（雷达式）
            ForEach(0..<3, id: \.self) { index in
                RippleRing(isActive: active, delay: Double(index) * 0.66)
            }
            Circle()
                .fill(active ? Theme.expense : Theme.brand)
                .frame(width: 72, height: 72)
            Image(systemName: active ? "waveform" : "mic.fill")
                .font(.system(size: 28))
                .foregroundColor(.white)
        }
        .contentShape(Circle())
        // 按住式录音：pressing true=按下开始，false=松开结束；
        // minimumDuration .infinity 让 perform 永不触发（纯按压状态检测）
        .onLongPressGesture(minimumDuration: .infinity, pressing: { pressing in
            if pressing {
                vm.beginHold()
            } else {
                vm.endHold()
            }
        }, perform: {})
        .disabled(vm.isParsing || vm.transcriber.isFinalizing)
    }

    private var submitButton: some View {
        Button {
            Task { await vm.parseIfNeeded() }
        } label: {
            HStack(spacing: 8) {
                if vm.isParsing {
                    ProgressView()
                        .tint(.white)
                }
                Text(vm.isParsing ? "解析中…" : "解析成账单")
                    .font(.system(size: 16, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(
                Capsule().fill(vm.hasText && !vm.transcriber.isRecording && !vm.transcriber.isFinalizing
                               ? Theme.brand
                               : Color(.systemFill))
            )
        }
        .foregroundColor(vm.hasText && !vm.transcriber.isRecording && !vm.transcriber.isFinalizing ? .white : Color(.placeholderText))
        .disabled(!vm.hasText || vm.isParsing || vm.transcriber.isRecording || vm.transcriber.isFinalizing)
    }
}

/// 麦克风发散光圈：激活时从按钮边缘向外扩散并淡出（三圈错峰，雷达式）。
/// 最大扩散半径按与提交按钮的间距校准：1.5 倍 = 边缘外扩 18pt < 间距 26pt，
/// 光晕不再压到提交按钮上（之前 1.9 倍会越界重叠）
private struct RippleRing: View {
    let isActive: Bool
    var delay: Double = 0
    @State private var pulsing = false

    var body: some View {
        Circle()
            .stroke(Theme.brand, lineWidth: 2)
            .frame(width: 72, height: 72)
            .scaleEffect(pulsing ? 1.5 : 1.0)
            .opacity(isActive ? (pulsing ? 0 : 0.5) : 0)
            .animation(isActive ? .easeOut(duration: 2.0).repeatForever(autoreverses: false).delay(delay) : nil, value: pulsing)
            .onChange(of: isActive) { active in
                if active { restartPulse() }
            }
            .onAppear {
                if isActive { restartPulse() }
            }
    }

    /// 先归零再触发，保证每次重新录音时 repeatForever 都从头起波
    private func restartPulse() {
        pulsing = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            pulsing = true
        }
    }
}
