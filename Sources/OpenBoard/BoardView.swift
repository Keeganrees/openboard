import OpenBoardCore
import SwiftUI

struct BoardView: View {
    let model: AppModel
    @AppStorage(SettingKey.showBacklogColumn) private var showsBacklog = true
    @ViewState private var scrollPosition = ScrollPosition(edge: .leading)
    @ViewState private var scrollGeometry: ScrollGeometry?
    @ViewState private var viewportWidth: CGFloat = 0

    private var drag: BoardDrag {
        model.boardDrag
    }

    private var columns: [Lane] {
        showsBacklog ? model.lanes : model.boardLanes
    }

    /// Lanes shrink a little (to `Board.minLaneWidth`) before the board scrolls sideways.
    private var laneWidth: CGFloat {
        let count = CGFloat(max(1, columns.count))
        let room = viewportWidth - 32 - Board.laneSpacing * count - AddLaneColumn.collapsedWidth
        return (room / count).clamped(to: Board.minLaneWidth...Board.laneWidth)
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: Board.laneSpacing) {
                ForEach(columns, id: \.id) { lane in
                    // The width is set here, not read inside the lane: a window resize changes it on every
                    // frame, and a lane that read it would rebuild all its cards each time.
                    LaneColumn(model: model, lane: lane, drag: drag)
                        .equatable()
                        .frame(width: laneWidth)
                }
                AddLaneColumn(model: model)
            }
            .environment(\.laneWidth, laneWidth)
            .padding(16)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, geometry in scrollGeometry = geometry }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            drag.viewportWidth = $0
            viewportWidth = $0
        }
        .coordinateSpace(.named(Board.space))
        .overlay(alignment: .topLeading) { LiftedCard(model: model, pointer: drag.pointer) }
        .onAppear { drag.scrollBy = scrollHorizontally(by:) }
        .contentShape(Rectangle())
        .onTapGesture { model.selectedTaskID = nil }
        .focusable()
        .focusEffectDisabled()
        .onDeleteCommand {
            if let task = model.selectedTask { model.requestDelete(task) }
        }
        .onExitCommand { model.selectedTaskID = nil }
    }

    private func scrollHorizontally(by step: CGFloat) {
        guard let scrollGeometry else { return }
        let limit = max(scrollGeometry.contentSize.width - scrollGeometry.containerSize.width, 0)
        let x = min(max(scrollGeometry.contentOffset.x + step, 0), limit)
        if x != scrollGeometry.contentOffset.x { scrollPosition.scrollTo(x: x) }
    }
}

private struct LaneColumn: View, Equatable {
    let model: AppModel
    let lane: Lane
    let drag: BoardDrag
    @AppStorage(SettingKey.doneWindow) private var doneWindow: DoneWindow = .month
    @AppStorage(SettingKey.newTaskPosition) private var newTaskPosition: NewTaskPosition = .bottom
    @AppStorage(SettingKey.density) private var density: CardDensity = .comfortable
    @ViewState private var viewportHeight: CGFloat = 0
    @Namespace private var placeholderSpace

    /// A lane is rebuilt when its own lane changes, or when something it reads from the model does (the
    /// model is observed). The board's width alone doesn't: it only changes the frame set around it.
    static func == (left: LaneColumn, right: LaneColumn) -> Bool {
        left.lane == right.lane && left.model === right.model && left.drag === right.drag
    }

    /// Where the dragged card would land, counted among the lane's other cards. `nil` when no drag is over this lane.
    private var dropSlot: Int? {
        guard let target = model.dragging?.target, target.laneID == lane.id else { return nil }
        return target.slot
    }

    private var tasks: [TaskItem] {
        model.visibleTasks(in: lane, doneCutoff: doneWindow.cutoffMillis)
    }

    /// The lane's cards without the one being dragged: the cards a drop slot is counted among.
    private var others: [TaskItem] {
        tasks.filter { $0.id != model.dragging?.taskID }
    }

    private var hiddenDoneCount: Int {
        guard lane.status == .done else { return 0 }
        return model.tasks(in: lane).filter(model.matchesFilters).count - tasks.count
    }

    private var isAdding: Bool {
        model.addingTaskInLaneID == lane.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LaneHeader(model: model, lane: lane, count: tasks.count)
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 8)

            ScrollView(.vertical) {
                content
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Board.space)) } action: {
                        drag.geometry.laneContents[lane.id] = $0
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
                    .frame(minHeight: viewportHeight, alignment: .top)
            }
            .scrollIndicators(.never)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: Board.laneCorner, style: .continuous)
                .fill(.quaternary.opacity(dropSlot == nil ? 0.3 : 0.5))
        )
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Board.space)) } action: {
            drag.geometry.lanes[lane.id] = $0
        }
        .onDisappear {
            drag.geometry.lanes[lane.id] = nil
            drag.geometry.laneContents[lane.id] = nil
        }
    }

    /// Each item carries its own gap below it instead of using stack spacing, so a dragged card that
    /// collapses to nothing leaves no gap. Stack spacing would keep one, and the cards under it would
    /// jump by that gap when the card lands.
    private var content: some View {
        // Lazy: a lane builds only the cards in view, so switching projects doesn't build every card
        // at once. (Drag math uses a card's measured height, or a typical one for cards not built.)
        LazyVStack(spacing: 0) {
            if isAdding && newTaskPosition == .top {
                spaced(NewTaskField(model: model, lane: lane))
            }
            ForEach(tasks, id: \.id) { task in
                if let dropSlot, others.firstIndex(where: { $0.id == task.id }) == dropSlot {
                    spaced(placeholder)
                }
                let isCollapsed = dropSlot != nil && model.dragging?.taskID == task.id
                BoardCard(model: model, task: task, drag: drag, isCollapsed: isCollapsed)
                    .padding(.bottom, isCollapsed ? 0 : density.spacing)
            }
            if let dropSlot, dropSlot >= others.count {
                spaced(placeholder)
            }
            if isAdding && newTaskPosition == .bottom {
                spaced(NewTaskField(model: model, lane: lane))
            }
            if tasks.isEmpty && !isAdding && dropSlot == nil {
                spaced(emptyHint)
            }
            if !isAdding {
                spaced(newTaskButton)
            }
            if hiddenDoneCount > 0 {
                Text("\(hiddenDoneCount) older hidden · \(doneWindow.title.lowercased()) shown")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func spaced(_ item: some View) -> some View {
        item.padding(.bottom, density.spacing)
    }

    private var emptyHint: some View {
        Text(model.hasActiveFilters ? "No matching tasks" : "Drop tasks here")
            .font(.callout)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(
                RoundedRectangle(cornerRadius: Board.cardCorner, style: .continuous)
                    .strokeBorder(.quaternary, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            )
    }

    private var newTaskButton: some View {
        Button {
            model.addingTaskInLaneID = lane.id
        } label: {
            Label("New task", systemImage: "plus")
                .font(.system(size: 12, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    private var placeholder: some View {
        DropPlaceholder(height: model.dragging?.height)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Board.space)) } action: {
                drag.geometry.placeholders[lane.id] = $0
            }
            .matchedGeometryEffect(id: "placeholder", in: placeholderSpace)
    }
}

/// A card that can be dragged. While it is dragged, its spot shows as a dashed outline; while the drag
/// is over its own lane, the spot closes, because the landing placeholder takes over.
private struct BoardCard: View {
    let model: AppModel
    let task: TaskItem
    let drag: BoardDrag
    let isCollapsed: Bool
    @GestureState private var isPressed = false

    private var isDragged: Bool {
        model.dragging?.taskID == task.id
    }

    var body: some View {
        TaskCard(
            task: task,
            identifier: model.identifier(of: task),
            labels: model.labels(of: task),
            module: model.module(of: task),
            isSelected: model.selectedTaskID == task.id,
            isRenaming: model.renamingTaskID == task.id,
            onTitleClick: { model.clickTitle(of: task) },
            onRename: { title in
                if let title { model.renameTask(task, to: title) } else { model.renamingTaskID = nil }
            }
        )
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Board.space)) } action: {
            drag.geometry.cards[task.id] = $0
        }
        .opacity(isDragged ? 0 : 1)
        .overlay {
            if isDragged && !isCollapsed && model.dragging?.isLanding == false {
                DropPlaceholder(height: nil, isOrigin: true)
            }
        }
        .frame(height: isCollapsed ? 0 : nil, alignment: .top)
        .clipped()
        .onTapGesture { model.selectedTaskID = task.id }
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named(Board.space))
                .updating($isPressed) { _, isPressed, _ in isPressed = true }
                .onChanged { drag.update(task, location: $0.location, start: $0.startLocation, model: model) }
                .onEnded { _ in drag.end(task, model: model) }
        )
        .onChange(of: isPressed) {
            guard !isPressed else { return }
            // A gesture cut short ends without onEnded; a normal one has already landed by the next turn.
            Task { drag.abandon(task, model: model) }
        }
        .contextMenu { TaskMenu(model: model, task: task) }
        .transaction { transaction in
            // The dropped card takes the lifted card's place at once; only the cards around it animate.
            if model.settlingTaskID == task.id { transaction.animation = nil }
        }
        .transition(.identity)
    }
}

/// Dashed outline where a dragged card will land (`isOrigin` false) or where it came from.
struct DropPlaceholder: View {
    let height: CGFloat?
    var isOrigin = false

    var body: some View {
        RoundedRectangle(cornerRadius: Board.cardCorner, style: .continuous)
            .fill(isOrigin ? AnyShapeStyle(.clear) : AnyShapeStyle(.tint.opacity(0.08)))
            .strokeBorder(
                isOrigin ? AnyShapeStyle(.secondary.opacity(0.6)) : AnyShapeStyle(.tint.opacity(0.7)),
                style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
            )
            .frame(height: isOrigin ? nil : Self.height(for: height))
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
    }

    static func height(for cardHeight: CGFloat?) -> CGFloat {
        max(cardHeight ?? 64, 44)
    }
}

private struct LaneHeader: View {
    let model: AppModel
    let lane: Lane
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            StatusIcon(status: lane.status)
            Text(lane.name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Text("\(count)")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(minWidth: 20, minHeight: 18)
                .background(Capsule().fill(.quaternary.opacity(0.8)))
            Spacer(minLength: 4)
            Group {
                Button {
                    model.addingTaskInLaneID = lane.id
                } label: {
                    Image(systemName: "plus")
                }
                .glassButton(circle: true)
                .help("Add a task to \(lane.name)")
                Menu {
                    LaneMenu(model: model, lane: lane)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .glassMenu(circle: true)
                .help("Lane options")
            }
            .controlSize(.small)
            .foregroundStyle(.secondary)
        }
        .contextMenu { LaneMenu(model: model, lane: lane) }
    }
}

struct LaneMenu: View {
    let model: AppModel
    let lane: Lane

    var body: some View {
        Button("Rename…") { model.laneBeingRenamed = lane }
        if lane.status != .backlog {
            Menu("Counts As") {
                Picker("Counts As", selection: Binding(get: { lane.status }, set: { model.setStatus($0, of: lane) })) {
                    ForEach(TaskStatus.boardKinds, id: \.self) { status in
                        Label(status.title, systemImage: status.symbol).tag(status)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Text("Tasks in this lane count as this status in")
                Text("progress, Home, and completion dates.")
            }
            Divider()
            Button("Move Left") { model.move(lane, by: -1) }
                .disabled(!model.canMove(lane, by: -1))
            Button("Move Right") { model.move(lane, by: 1) }
                .disabled(!model.canMove(lane, by: 1))
            Divider()
            Button("Delete Lane…", role: .destructive) { model.lanePendingDeletion = lane }
        }
    }
}

/// A round + after the last lane; it opens into a name field.
private struct AddLaneColumn: View {
    let model: AppModel
    @ViewState private var isEditing = false
    @ViewState private var name = ""
    @FocusState private var isFocused: Bool
    @Environment(\.laneWidth) private var laneWidth

    static let collapsedWidth: CGFloat = 36

    var body: some View {
        if isEditing {
            TextField("Lane name", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .focused($isFocused)
                .onAppear { isFocused = true }
                .onSubmit {
                    model.createLane(named: name)
                    close()
                }
                .onExitCommand { close() }
                .onChange(of: isFocused) { if !isFocused { close() } }
                .padding(.horizontal, 12)
                .frame(width: laneWidth, height: 44, alignment: .leading)
                .liquidGlass(in: RoundedRectangle(cornerRadius: Board.laneCorner, style: .continuous))
        } else {
            Button {
                isEditing = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: Self.collapsedWidth, height: Self.collapsedWidth)
                    .contentShape(Circle())
                    .liquidGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .focusEffectDisabled()
            .help("Add Lane")
            .accessibilityLabel("Add Lane")
            .padding(.top, 4)
        }
    }

    private func close() {
        name = ""
        isEditing = false
    }
}

private struct LaneWidthKey: EnvironmentKey {
    static let defaultValue = Board.laneWidth
}

extension EnvironmentValues {
    /// The width every lane uses right now, so the board fits the window when it can.
    var laneWidth: CGFloat {
        get { self[LaneWidthKey.self] }
        set { self[LaneWidthKey.self] = newValue }
    }
}
