import SwiftUI

// 行内"更多操作"菜单的触发按钮：点击时上报自身位置和动作，
// 卡片由工作区顶层 overlay 渲染（见 LedgerView 的 menuOverlay）——
// 顶层渲染 + 垫底捕获层，点卡片外任意位置必收起，不依赖行层级。
struct MenuContext {
    let rowID: String
    let frame: CGRect
    let onEdit: () -> Void
    let onDelete: () -> Void
}

struct RowActionMenu: View {
    let rowID: String
    @Binding var openMenu: MenuContext?
    var coordinateSpace: String
    let onEdit: () -> Void
    let onDelete: () -> Void
    var editLabel = "编辑"
    var deleteLabel = "删除"

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var open: Bool { openMenu?.rowID == rowID }

    private var menuAnim: Animation? {
        reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86, blendDuration: 0.1)
    }

    var body: some View {
        GeometryReader { geo in
            Button {
                withAnimation(menuAnim) {
                    openMenu = open ? nil : MenuContext(rowID: rowID,
                                                        frame: geo.frame(in: .named(coordinateSpace)),
                                                        onEdit: onEdit,
                                                        onDelete: onDelete)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(open ? accent : muted)
                    .frame(width: 26, height: 26)
                    .background(open ? DS.tintSoft : .clear, in: Circle())
                    .contentShape(Circle())
            }
            // 菜单打开时隐藏按钮本体；点击由顶层捕获层接管（收起）
            .opacity(open ? 0 : 1)
            .allowsHitTesting(!open)
            .buttonStyle(.plain)
            .accessibilityLabel("更多操作")
        }
        .frame(width: 26, height: 26)
    }
}

// 菜单卡（顶层渲染）：两行 编辑/删除；关闭靠点卡片外任意位置（垫底捕获层）。
// 定位：卡片右上对齐按钮右下，offset x −8 / y +6；宽 122，高 72。
struct RowActionCard: View {
    let context: MenuContext
    let onDismiss: () -> Void

    static let width: CGFloat = 122
    static let height: CGFloat = 72

    var body: some View {
        VStack(spacing: 2) {
            MenuItemButton(icon: "pencil", label: "编辑", tint: accent) {
                onDismiss()
                context.onEdit()
            }
            MenuItemButton(icon: "trash", label: "删除", tint: DS.expense) {
                onDismiss()
                context.onDelete()
            }
        }
        .padding(5)
        .frame(width: Self.width)
        .background(DS.cardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(DS.cardStroke, lineWidth: 1))
        .shadow(color: DS.cardShadow, radius: 12, x: 0, y: 5)
    }
}

// 菜单行：统一图标+文字+悬停反馈
private struct MenuItemButton: View {
    let icon: String
    let label: String
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(hovering ? DS.tintSoft : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
    }
}

// 确认卡：替代系统 alert / confirmationDialog。
// 遮罩 + 居中白色 Bento 卡；危险操作红色实心，普通操作蓝色实心；Esc 或点遮罩取消。
struct ConfirmCard: View {
    let title: String
    var message: String? = nil
    var confirmLabel = "删除"
    var cancelLabel = "取消"
    var destructive = true
    let onConfirm: () -> Void
    let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            scrim
            card
        }
        .transition(.scale(scale: 0.94).combined(with: .opacity))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .onExitCommand { onCancel() } // Esc 取消
    }

    // 遮罩：轻暗 + 毛玻璃，点它取消
    private var scrim: some View {
        Rectangle()
            .fill(DS.cardShadow)
            .background(.ultraThinMaterial)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { onCancel() }
            .accessibilityHidden(true)
    }

    // 卡片：标题 + 说明 + 取消/确认
    private var card: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(ink)
                .accessibilityAddTraits(.isHeader)
            if let message, !message.isEmpty {
                Text(message)
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons.padding(.top, 7)
        }
        .padding(20)
        .frame(width: 318, alignment: .leading)
        .background(DS.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(DS.cardStroke, lineWidth: 1))
        .shadow(color: DS.cardShadow, radius: 26, x: 0, y: 12)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button(action: onCancel) {
                Text(cancelLabel)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(ink)
                    .padding(.horizontal, 18)
                    .frame(height: 34)
                    .background(DS.tintSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)

            Button(action: onConfirm) {
                Text(confirmLabel)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(height: 34)
                    .background(destructive ? DS.expense : accent,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            .accessibilityLabel(destructive ? "\(confirmLabel)（不可恢复）" : confirmLabel)
        }
    }
}
