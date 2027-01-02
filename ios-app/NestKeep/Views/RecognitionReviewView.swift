import SwiftUI
import UIKit

/// 识图审阅页：查看识别结果并填写「我的审阅批注」，记录识别有问题的地方，随图片/标签一起作为训练素材。
struct RecognitionReviewView: View {
    let task: RecognitionTask
    @ObservedObject private var center = RecognitionTaskCenter.shared
    @Environment(\.dismiss) private var dismiss

    @State private var note: String
    @State private var isSaving = false
    @State private var isUndoing = false
    @State private var showUndoConfirm = false
    @State private var errorMessage: String?
    @State private var showImagePreview = false
    @State private var accounts: [Account] = []
    @State private var categories: [TransactionCategory] = []

    private let quickNotes = ["金额识别错误", "分类识别错误", "账户识别错误", "标签识别错误", "多识别了一笔", "漏识别了一笔"]

    init(task: RecognitionTask) {
        self.task = task
        _note = State(initialValue: task.reviewNote ?? "")
    }

    private var transactions: [ReceiptRecognizer.Recognized] {
        task.transactions ?? []
    }

    private var importedCount: Int {
        center.importedCount(for: task.taskId)
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    summaryCard

                    imageSection

                    if !transactions.isEmpty {
                        resultSection
                    }

                    noteSection

                    if importedCount > 0 {
                        undoSection
                    }
                }
                .padding(16)
                .padding(.bottom, 24)
            }
            .background(Color(UIColor.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("识图审阅")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(Theme.brand)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        save()
                    } label: {
                        if isSaving {
                            ProgressView().scaleEffect(0.8)
                        } else {
                            Text("保存").fontWeight(.semibold)
                        }
                    }
                    .disabled(isSaving)
                    .foregroundColor(Theme.brand)
                }
            }
        }
        .navigationViewStyle(.stack)
        .fullScreenCover(isPresented: $showImagePreview) {
            RecognitionImageZoomView(url: RecognitionTaskService.imageURL(taskId: task.taskId))
        }
        .alert("撤销本次自动入账？", isPresented: $showUndoConfirm) {
            Button("撤销并删除交易", role: .destructive) {
                undoImport()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本次自动入账的 \(importedCount) 笔交易（任务记录、图片和批注会保留）。撤销后不会再次自动入账，可在任务列表点开手动确认入账。")
        }
        .task {
            accounts = (try? await AppDataStore.shared.getAccounts()) ?? []
            categories = (try? await AppDataStore.shared.getCategories()) ?? []
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "photo.on.rectangle.angled")
                    .foregroundColor(Theme.brand)
                Text(sourceTitle(task.source))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(HomePalette.ink)
                Spacer(minLength: 0)
                Text(timeString(task.createdAt))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 12) {
                let imported = center.importedCount(for: task.taskId)
                if imported > 0 {
                    Label("已入账 \(imported) 笔", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.brand)
                }
                if task.reviewed == true {
                    Label("已批注", systemImage: "square.and.pencil")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.brand)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(UIColor.secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    private var imageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("上传图片")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(HomePalette.ink)

            Button {
                showImagePreview = true
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    CachedAsyncImage(url: RecognitionTaskService.imageURL(taskId: task.taskId)) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        ZStack {
                            Color(UIColor.tertiarySystemGroupedBackground)
                            Image(systemName: "photo")
                                .font(.system(size: 26))
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .clipped()
                    .cornerRadius(14)

                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                        Text("点击查看大图")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.55))
                    .clipShape(Capsule())
                    .padding(8)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var resultSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("识别结果（\(transactions.count) 笔）")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(HomePalette.ink)

            VStack(spacing: 0) {
                ForEach(Array(transactions.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Divider().padding(.leading, 12)
                    }
                    resultRow(item)
                }
            }
            .background(Color(UIColor.secondarySystemGroupedBackground))
            .cornerRadius(14)
        }
    }

    private func resultRow(_ item: ReceiptRecognizer.Recognized) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.comment?.isEmpty == false ? item.comment! : "（无备注）")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(HomePalette.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(amountText(item))
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(item.transactionType == .income ? Theme.income : HomePalette.ink)
            }
            HStack(spacing: 8) {
                Text(typeTitle(item))
                Text(categoryName(item.categoryId))
                Text(accountName(item.sourceAccountId))
                if let ids = item.tagIds, !ids.isEmpty {
                    Text("标签 \(ids.count) 个")
                }
            }
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("我的审阅批注")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(HomePalette.ink)
                Spacer(minLength: 0)
                if !note.isEmpty {
                    Button("清空") { note = "" }
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(quickNotes, id: \.self) { text in
                        Button {
                            appendQuickNote(text)
                        } label: {
                            Text(text)
                                .font(.system(size: 12))
                                .foregroundColor(Theme.brand)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Theme.brand.opacity(0.1))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            ZStack(alignment: .topLeading) {
                if note.isEmpty {
                    Text("描述识别结果哪里有问题，例如：第二笔金额不对，应为 38 元；不该给多笔账单都加「拼多多」标签…")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary.opacity(0.8))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 14)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $note)
                    .font(.system(size: 14))
                    .frame(minHeight: 130)
                    .padding(6)
                    .scrollContentBackgroundHiddenIfAvailable()
            }
            .background(Color(UIColor.secondarySystemGroupedBackground))
            .cornerRadius(12)

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.expense)
            }

            Text("批注会跟图片、最终识别结果一起保存并用于训练素材导出，后续可整理成纠错规则或微调数据。")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
    }

    private var undoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                showUndoConfirm = true
            } label: {
                HStack(spacing: 8) {
                    if isUndoing {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Image(systemName: "arrow.uturn.backward.circle")
                    }
                    Text(isUndoing ? "正在撤销…" : "撤销本次自动入账（删除 \(importedCount) 笔交易）")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(Theme.expense.opacity(0.1))
                .foregroundColor(Theme.expense)
                .cornerRadius(12)
            }
            .disabled(isUndoing)

            Text("删除本次识图自动创建的账本交易，任务、图片和批注保留；撤销后不会再次自动入账，如需入账可在任务列表点开手动确认。")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
    }

    private func undoImport() {
        guard !isUndoing else { return }
        isUndoing = true
        errorMessage = nil
        Task { @MainActor in
            let error = await center.undoImport(taskId: task.taskId)
            isUndoing = false
            if let error {
                errorMessage = "撤销失败：\(error)"
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            }
        }
    }

    private func appendQuickNote(_ text: String) {
        if note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            note = text
        } else if !note.contains(text) {
            note += "；" + text
        }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            let error = await center.saveReview(taskId: task.taskId, note: trimmed)
            isSaving = false
            if let error {
                errorMessage = "保存失败：\(error)"
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            }
        }
    }

    private func sourceTitle(_ source: String?) -> String {
        switch source {
        case "screenshot": return "截图自动识图"
        case "share": return "分享识图"
        default: return "手动识图"
        }
    }

    private func timeString(_ timestamp: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private func typeTitle(_ item: ReceiptRecognizer.Recognized) -> String {
        switch item.transactionType {
        case .income: return "收入"
        case .expense: return "支出"
        case .transfer: return "转账"
        case .modifyBalance: return "余额调整"
        }
    }

    private func amountText(_ item: ReceiptRecognizer.Recognized) -> String {
        let cents = item.sourceAmount ?? item.destinationAmount ?? 0
        let value = Double(cents) / 100.0
        return String(format: "¥%.2f", value)
    }

    private func categoryName(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return "未识别分类" }
        for c in categories {
            if c.id == id { return c.name }
            if let hit = c.subCategories?.first(where: { $0.id == id }) { return hit.name }
        }
        return "分类 \(id)"
    }

    private func accountName(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return "未识别账户" }
        return accounts.first { $0.id == id }?.name ?? "账户 \(id)"
    }
}

private extension View {
    @ViewBuilder
    func scrollContentBackgroundHiddenIfAvailable() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self
        }
    }
}

/// 识图原图全屏查看：黑底、可双指缩放（1x~4x），点右上角关闭。
struct RecognitionImageZoomView: View {
    let url: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CachedAsyncImage(url: url) { image in
                image.resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = min(max(lastScale * value, 1), 4)
                            }
                            .onEnded { _ in
                                lastScale = scale
                            }
                    )
            } placeholder: {
                ProgressView()
                    .tint(.white)
            }

            VStack {
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(Color.black.opacity(0.55))
                            .clipShape(Circle())
                    }
                    .padding(16)
                }
                Spacer()
            }
        }
    }
}
