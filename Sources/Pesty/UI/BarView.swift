import SwiftUI

struct BarView: View {
    let searchBridge: BarSearchFieldBridge
    @Bindable private var store = ClipboardStore.shared
    @Bindable private var settings = Settings.shared
    @State private var insertionIndex: Int?

    private var searchIsActive: Bool {
        store.barInputMode == .search || !store.searchText.isEmpty
    }

    private var searchTextBinding: Binding<String> {
        Binding(
            get: { store.searchText },
            set: { AppController.shared.updateBarSearchText($0) }
        )
    }

    var body: some View {
        ZStack {
            panelBackground
        }
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                topBar
                ClipTypeFilterBar()
                strip
            }
        }
        .overlay(alignment: .top) {
            if settings.showBarResizeHandle {
                BarResizeHandle(
                    accessibilityValue: CGFloat(settings.barHeight),
                    onBegin: AppController.shared.beginBarResize,
                    onChange: AppController.shared.updateBarResize,
                    onEnd: AppController.shared.endBarResize,
                    onCancel: AppController.shared.cancelBarResize,
                    onAccessibilityAdjustment: AppController.shared.adjustBarHeight)
            }
        }
        .clipShape(RoundedCorners(radius: Theme.cornerRadius, corners: [.topLeft, .topRight]))
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var panelBackground: some View {
        if #available(macOS 26.0, *) {
            Color.clear
        } else {
            VisualEffectView(material: .popover)
            Theme.panelTint
        }
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            if CloudSyncService.available && settings.cloudKitSync { syncButton }
            searchIndicator
            PinboardTabs()
                .layoutPriority(1)
            Spacer(minLength: 8)
            if store.multiSelectedIDs.count > 1 {
                bulkDeleteButton
            }
            if store.hasUndoableDeletion {
                undoButton
            }
            #if !MAS
            stackButton
            #endif
            moreMenu
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
    }

    private var syncButton: some View {
        Button {
            AppController.shared.setCloudSync(false)
        } label: {
            Image(systemName: "checkmark.icloud.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.selection)
        }
        .buttonStyle(.plain)
        .help("Turn off iCloud sync")
    }

    private var searchIndicator: some View {
        HStack(spacing: searchIsActive ? 6 : 0) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(searchIsActive ? Theme.chromeTextPrimary : Theme.chromeTextSecondary)
                .accessibilityHidden(true)

            // Kept mounted even in the compact state: the key monitor can
            // focus it synchronously and return the same first key event, so
            // type-anywhere search never loses a character.
            NativeBarSearchField(
                text: searchTextBinding,
                bridge: searchBridge,
                onBegin: { AppController.shared.setBarSearchEditing(true) },
                onEnd: { AppController.shared.setBarSearchEditing(false) },
                onSubmit: { AppController.shared.pasteSelected() },
                onCancel: { AppController.shared.cancelBarSearchOrHide() },
                onMoveSelection: { store.moveSelection(by: $0) }
            )
            .frame(minWidth: searchIsActive ? 120 : 0,
                   idealWidth: searchIsActive ? 180 : 0,
                   maxWidth: searchIsActive ? 260 : 0,
                   alignment: .leading)
            .opacity(searchIsActive ? 1 : 0)
            .allowsHitTesting(searchIsActive)
            .accessibilityHidden(!searchIsActive)

            if searchIsActive {
                Button {
                    AppController.shared.clearBarSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12)).foregroundStyle(Theme.chromeTextTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, searchIsActive ? 10 : 0)
        .frame(height: 30)
        .background(searchIsActive ? Theme.fieldBG : Color.clear, in: Capsule())
        // Without this, the search field competes for space with the
        // Pinboard tabs' ScrollView in the same HStack and can get squeezed
        // below its intended width — an active query needs to keep its
        // requested width over the (infinitely flexible) tab strip.
        .layoutPriority(searchIsActive ? 2 : 0)
        .animation(.easeOut(duration: 0.15), value: searchIsActive)
    }

    private var bulkDeleteButton: some View {
        let count = store.multiSelectedIDs.count
        return Button(role: .destructive) {
            AppController.shared.deleteEffectiveSelection()
        } label: {
            Label("Delete \(count)", systemImage: "trash")
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .help("Delete \(count) selected clips (⌘⌫)")
        .accessibilityLabel("Delete \(count) selected clips")
    }

    private var undoButton: some View {
        Button {
            store.undoLastDelete()
        } label: {
            Label("Undo", systemImage: "arrow.uturn.backward")
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .help("Undo the last deletion (⌘Z), available for 5 minutes")
        .accessibilityLabel("Undo last deletion")
    }

    #if !MAS
    private var stackButton: some View {
        let active = PasteStack.shared.isActive
        return Button { AppController.shared.togglePasteStack() } label: {
            Image(systemName: active ? "square.stack.3d.up.fill" : "square.stack.3d.up")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(active ? Theme.selection : Theme.chromeTextSecondary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(active ? "End Paste Stack (⌘⇧C)" : "Start Paste Stack (⌘⇧C)")
        .accessibilityLabel(active ? "End Paste Stack" : "Start Paste Stack")
    }
    #endif

    private var moreMenu: some View {
        Menu {
            Button { AppController.shared.showSettings() } label: {
                Label("Settings…", systemImage: "gearshape")
            }
            Button { store.cycleTypeFilter() } label: {
                Label("Cycle Type Filter", systemImage: "line.3.horizontal.decrease.circle")
            }
            Button { AppController.shared.requestCollectionDeletion(.history) } label: {
                Label("Clear History", systemImage: "trash")
            }
            Divider()
            Button { AppController.shared.showAbout() } label: {
                Label("About Pesty", systemImage: "info.circle")
            }
            Button { NSApp.terminate(nil) } label: {
                Label("Quit Pesty", systemImage: "power")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.chromeTextSecondary)
                .frame(width: 30, height: 30)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 34)
        .fixedSize()
    }

    /// Identifies the padded scroll content, so a presentation reset can land
    /// on the strip's natural resting offset - anchoring the first card's
    /// leading edge instead would scroll the horizontal inset out of view.
    private static let stripStartID = "stripStart"

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: Theme.cardSpacing) {
                    ForEach(Array(store.visibleItems.enumerated()), id: \.element.id) { index, item in
                        ClipCardView(item: item,
                                     index: index,
                                     selected: store.isSelected(item.id))
                            .id(item.id)
                            .transition(.asymmetric(
                                insertion: .scale(scale: 0.92).combined(with: .opacity),
                                removal: .opacity))
                    }
                }
                .padding(.horizontal, Theme.cardStripHorizontalPadding)
                .padding(.top, 10)
                .padding(.bottom, 26)
                .animation(.spring(response: 0.34, dampingFraction: 0.8), value: store.visibleItems.count)
                .overlay(alignment: .leading) { insertionMarker }
                .onDrop(of: [.pestyClip],
                        delegate: PinboardStripDrop(store: store, insertionIndex: $insertionIndex))
                .id(Self.stripStartID)
            }
            .onChange(of: store.barPresentationToken) { _, _ in
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(Self.stripStartID, anchor: .leading)
                }
            }
            .onChange(of: store.selectedID) { _, id in
                guard let id, !store.selectionIsPointerDriven else { return }
                scrollToSelected(id, proxy: proxy)
            }
            .onChange(of: settings.selectedClipPosition) { _, _ in
                guard let id = store.selectedID else { return }
                scrollToSelected(id, proxy: proxy)
            }
            .overlay { if store.visibleItems.isEmpty { emptyState } }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var insertionMarker: some View {
        if let insertionIndex {
            Capsule()
                .fill(Theme.selection)
                .frame(width: 4)
                .padding(.top, 10)
                .padding(.bottom, 26)
                .offset(x: PinboardStripDrop.gapX(insertionIndex) - 2)
                .allowsHitTesting(false)
        }
    }

    /// The anchor preference decides whether the strip parks the selected
    /// card centered or against the right edge, Paste-style.
    private func scrollToSelected(_ id: UUID, proxy: ScrollViewProxy) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) {
            proxy.scrollTo(id, anchor: settings.selectedClipPosition == .rightEdge ? .trailing : .center)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: emptyStateSymbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.chromeTextTertiary)
            Text(emptyStateMessage)
                .font(.system(size: 13))
                .foregroundStyle(Theme.chromeTextSecondary)
            if store.typeFilter != nil, !store.sourceItems.isEmpty {
                Button {
                    store.typeFilter = nil
                } label: {
                    Label("Clear Type Filter", systemImage: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Show every clip type again")
            }
        }
    }

    private var emptyStateSymbol: String {
        if store.searchText.isEmpty, store.typeFilter != nil, !store.sourceItems.isEmpty {
            return "line.3.horizontal.decrease.circle"
        }
        return store.searchText.isEmpty ? "doc.on.clipboard" : "magnifyingglass"
    }

    private var emptyStateMessage: String {
        let query = store.searchText
        let filteredType = store.typeFilter
        if !query.isEmpty {
            if let filteredType {
                return String(localized: "No \(filteredType.inlineLabel) matches for “\(query)”")
            }
            return String(localized: "No matches for “\(query)”")
        }
        // A filter can only narrow a collection that has clips; when everything
        // is gone, "Nothing copied yet" is the truthful state.
        if let filteredType, !store.sourceItems.isEmpty {
            return String(localized: "No \(filteredType.inlineLabel) clips in this collection")
        }
        return String(localized: "Nothing copied yet")
    }
}

struct RoundedCorners: Shape {
    var radius: CGFloat
    var corners: RectCorner

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let tl = corners.contains(.topLeft) ? radius : 0
        let tr = corners.contains(.topRight) ? radius : 0
        let bl = corners.contains(.bottomLeft) ? radius : 0
        let br = corners.contains(.bottomRight) ? radius : 0
        p.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.maxX - tr, y: rect.minY + tr), radius: tr,
                 startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        p.addArc(center: CGPoint(x: rect.maxX - br, y: rect.maxY - br), radius: br,
                 startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        p.addArc(center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl), radius: bl,
                 startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        p.addArc(center: CGPoint(x: rect.minX + tl, y: rect.minY + tl), radius: tl,
                 startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

struct RectCorner: OptionSet {
    let rawValue: Int
    static let topLeft = RectCorner(rawValue: 1 << 0)
    static let topRight = RectCorner(rawValue: 1 << 1)
    static let bottomLeft = RectCorner(rawValue: 1 << 2)
    static let bottomRight = RectCorner(rawValue: 1 << 3)
}
