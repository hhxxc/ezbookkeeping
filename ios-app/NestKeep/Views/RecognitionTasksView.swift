import SwiftUI

/// 识图任务列表：展示异步识别进度（进度条）、失败原因，完成后点开进入现有识别结果确认页。
struct RecognitionTasksView: View {
    @ObservedObject private var center = RecognitionTaskCenter.shared
    @Environment(\.dismiss) private var dismiss
    @State private var reviewingTask: RecognitionTask?
    /// 侧滑返回退出动画的偏移量（拖动中不逐帧更新，避免整页重绘卡顿）
    @State private var dragOffset: CGFloat = 0
    /// 是否正在执行侧滑返回退出动画
    @State private var isSwipingBack = false

    var body: some View {
        ZStack {
            Color(UIColor.systemGroupedBackground).ignoresSafeArea()
            NavigationView {
            ScrollView {
                VStack(spacing: 12) {
                    if let error = center.lastError, !error.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(Theme.expense)
                            Text(error)
                                .font(.system(size: 13))
                                .foregroundColor(Theme.expense)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(Theme.expense.opacity(0.08))
                        .cornerRadius(12)
                    }

                    if center.tasks.isEmpty {
                        emptyState
                    } else {
                        ForEach(center.tasks) { task in
                            taskRow(task)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .background(Color(UIColor.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("识图任务")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $reviewingTask) { task in
                if center.importedCount(for: task.taskId) > 0 {
                    RecognitionReviewView(task: task)
                } else {
                    AIReceiptView(initialResults: task.transactions ?? [],
                                  taskImageURL: RecognitionTaskService.imageURL(taskId: task.taskId),
                                  onClose: {
                        reviewingTask = nil
                    }, onAdded: { count, finalItems, transactionIds in
                        center.markImported(taskId: task.taskId,
                                            count: count,
                                            transactions: finalItems,
                                            transactionIds: transactionIds)
                    })
                }
            }
            }
            .offset(x: dragOffset)
            .simultaneousGesture(backSwipeGesture)
        }
        .onAppear {
            Task {
                await center.refresh()
                openDeepLinkedTaskIfReady()
            }
        }
        .onReceive(center.$tasks) { _ in
            openDeepLinkedTaskIfReady()
        }
    }

    /// 屏幕边缘侧滑返回（左边缘向右滑 / 右边缘向左滑均可）。
    /// 拖动过程不逐帧写 @State / 重绘整页（iOS 15 上逐帧 offset 整棵 NavigationView 会明显掉帧），
    /// 只在手势结束时一次性做 0.18s 退场动画再 dismiss，保证跟手触发顺滑。
    private var backSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onEnded { value in
                guard !isSwipingBack,
                      let dx = edgeBackTranslation(value),
                      abs(dx) > 60 || abs(value.predictedEndTranslation.width) > 140 else { return }
                isSwipingBack = true
                let width = UIScreen.main.bounds.width
                withAnimation(.easeOut(duration: 0.18)) {
                    dragOffset = dx > 0 ? width : -width
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    dismiss()
                }
            }
    }

    /// 仅在左右边缘起手且水平位移占优时认定为侧滑返回，避免和列表纵向滚动冲突
    private func edgeBackTranslation(_ value: DragGesture.Value) -> CGFloat? {
        let width = UIScreen.main.bounds.width
        let dx = value.translation.width
        let dy = value.translation.height
        guard abs(dx) > abs(dy) else { return nil }
        if value.startLocation.x <= 34 && dx > 0 { return dx }
        if value.startLocation.x >= width - 34 && dx < 0 { return dx }
        return nil
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 34))
                .foregroundColor(.secondary)
            Text("暂无识图任务")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.primary)
            Text("截图后回到巢记、分享到巢记，或点首页「AI 识图」选图，都会自动创建识图任务；完成后会推送提醒。")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .padding(.top, 80)
    }

    private func taskRow(_ task: RecognitionTask) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                CachedAsyncImage(url: RecognitionTaskService.imageURL(taskId: task.taskId)) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    ZStack {
                        Color(UIColor.tertiarySystemGroupedBackground)
                        Image(systemName: "photo")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                    }
                }
                .frame(width: 44, height: 44)
                .clipped()
                .cornerRadius(8)

                statusIcon(task)

                VStack(alignment: .leading, spacing: 3) {
                    Text(sourceTitle(task.source))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.primary)
                    Text(timeString(task.createdAt))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }

                Spacer(minLength: 0)

                if task.isCompleted {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                } else if !task.isActive {
                    Button {
                        Task { await center.delete(task) }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                }
            }

            if task.isActive {
                ProgressView(value: Double(task.progress), total: 100)
                    .progressViewStyle(.linear)
                    .tint(Theme.brand)

                HStack(spacing: 6) {
                    Text(task.progressText?.isEmpty == false ? task.progressText! : (task.isPending ? "排队中" : "AI 识别中"))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                    Text("\(task.progress)%")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(Theme.brand)
                }
            } else if task.isCompleted {
                let count = task.transactionCount ?? task.transactions?.count ?? 0
                let imported = center.importedCount(for: task.taskId)
                if imported > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13))
                            Text("已自动入账 \(imported) 笔")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundColor(Theme.brand)
                        if let note = center.autoImportNotes[task.taskId], !note.isEmpty {
                            Text(note)
                                .font(.system(size: 12))
                                .foregroundColor(Theme.expense)
                        }
                        reviewLine(task)
                    }
                } else if center.isAutoImporting(task.taskId) {
                    HStack(spacing: 6) {
                        ProgressView()
                            .scaleEffect(0.7)
                        Text("已识别 \(count) 笔，正在自动入账…")
                            .font(.system(size: 13))
                            .foregroundColor(Theme.brand)
                    }
                } else if let note = center.autoImportNotes[task.taskId], !note.isEmpty {
                    Text(note)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.expense)
                } else if task.importUndone == true {
                    Text("已撤销自动入账（\(count) 笔），点开可手动入账")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                } else {
                    Text("已识别 \(count) 笔交易，点开查看并入账")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.brand)
                }
            } else {
                Text(task.errorMessage?.isEmpty == false ? task.errorMessage! : "识别失败，请重试")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.expense)
                    .lineLimit(3)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(UIColor.secondarySystemGroupedBackground))
        .cornerRadius(14)
        .contentShape(Rectangle())
        .onTapGesture {
            if task.isCompleted {
                reviewingTask = task
            }
        }
    }

    /// 审阅批注状态 / 入口提示
    @ViewBuilder
    private func reviewLine(_ task: RecognitionTask) -> some View {
        if let note = task.reviewNote, !note.isEmpty {
            HStack(alignment: .top, spacing: 4) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 11))
                Text("批注：\(note)")
                    .font(.system(size: 12))
                    .lineLimit(2)
            }
            .foregroundColor(.secondary)
        } else {
            Text("点开可查看结果并添加审阅批注")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder
    private func statusIcon(_ task: RecognitionTask) -> some View {
        if task.isActive {
            ProgressView()
                .scaleEffect(0.8)
                .frame(width: 28, height: 28)
        } else if task.isCompleted {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 22))
                .foregroundColor(Theme.brand)
                .frame(width: 28, height: 28)
        } else {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 22))
                .foregroundColor(Theme.expense)
                .frame(width: 28, height: 28)
        }
    }

    private func sourceTitle(_ source: String?) -> String {
        switch source {
        case "screenshot":
            return "截图自动识图"
        case "share":
            return "分享识图"
        default:
            return "手动识图"
        }
    }

    private func timeString(_ timestamp: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private func openDeepLinkedTaskIfReady() {
        if let task = center.consumePendingDeepLinkIfReady() {
            if center.importedCount(for: task.taskId) == 0 {
                reviewingTask = task
            }
        }
    }
}
