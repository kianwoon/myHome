import HomeSchedules
import SwiftUI
import TuyaCloud

/// Scheduler: every device's own schedules in one list (docs/scheduler-design.md). A tap on a row
/// opens its device; the row's menu edits or deletes the schedule.
struct SchedulerView: View {
    let schedules: MobileSchedules
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    @ObservedObject private var center: ScheduleCenter

    @State private var path: [String] = []
    /// A light's page is a full screen of its own, as from its tile.
    @State private var lightPage: BriturnTarget?
    @State private var room: String?
    @State private var editing: EditTarget?
    @State private var editingLight: ScheduleRow?
    @State private var deleting: ScheduleRow?

    private struct EditTarget: Identifiable {
        let model: ScheduleModel
        let actions: [DatapointControl]
        let item: TuyaScheduleItem
        var id: String { model.row.id + item.id }
    }

    private let words = ScheduleWording()
    private var controls: GlowTheme.Metrics.Controls { GlowTheme.metrics.controls }

    init(schedules: MobileSchedules, context: HomeContext, layout: HomeLayout) {
        self.schedules = schedules
        self.context = context
        self.layout = layout
        center = schedules.center
    }

    var body: some View {
        let owners = center.owners
        let board = ScheduleBoard(owners: owners, room: room)
        NavigationStack(path: $path) {
            List {
                header(board, rooms: ScheduleBoard.rooms(owners))
                if board.isEmpty, center.completedAt != nil {
                    GlowSection { Text(SchedulerText.empty.string).foregroundStyle(.glassSubtext) }
                }
                section(.active, board.active)
                section(.paused, board.paused)
                unreadSection(board.unread)
            }
            .glowForm()
            .toolbar(.hidden, for: .navigationBar)
            .refreshable { await center.refresh() }
            .navigationDestination(for: String.self, destination: devicePage)
        }
        .fontDesign(GlowTheme.fontDesign)
        // Read again when the home's devices arrive or change, and each time the page is opened.
        .task(id: schedules.scheduleOwners.map(\.id)) { await center.refresh() }
        // The device page can change schedules too.
        .onChange(of: path) { before, after in
            let left = Set(before).subtracting(after)
            let members = schedules.scheduleOwners.filter { left.contains($0.id) }.flatMap(\.members).map(\.id)
            if !members.isEmpty { Task { await center.refresh(memberIDs: members) } }
        }
        .sheet(item: $lightPage) { BriturnLightPage(model: context.briturn, target: $0) }
        .sheet(item: $editingLight) { row in
            LightScheduleEditView(row: row) { edit in Task { await center.editLight(row, edit) } }
        }
        .sheet(item: $editing) { target in
            ScheduleEditView(model: target.model, actions: target.actions, item: target.item)
                .onDisappear { Task { await center.refresh(memberIDs: [target.model.row.id]) } }
        }
        .alert(SchedulerText.deleteTitle.string, isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { row in
            Button(SchedulerText.confirmDelete.string, role: .destructive) { Task { await center.remove(row) } }
            Button(SchedulerText.cancel.string, role: .cancel) {}
        } message: { Text(words.deleteMessage($0)) }
        .alert(words.noticeTitle(center.notice), isPresented: noticeShown, presenting: center.notice) { notice in
            if let list = words.lostList(notice) {
                Button(SchedulerText.noticeCopy.string) { UIPasteboard.general.string = list }
            }
            Button(SchedulerText.noticeClose.string, role: .cancel) {}
        } message: { Text(words.notice($0)) }
    }

    /// Waits for a form, light page or question to close: only one of them can be on screen.
    private var noticeShown: Binding<Bool> {
        let isCovered = editingLight != nil || editing != nil || deleting != nil || lightPage != nil
        return Binding(get: { center.notice != nil && !isCovered }, set: { if !$0 { center.notice = nil } })
    }

    // MARK: - Header

    private func header(_ board: ScheduleBoard, rooms: [String]) -> some View {
        VStack(alignment: .leading, spacing: controls.titleSpacing) {
            HStack {
                Spacer(minLength: 0)
                Menu {
                    Picker(SchedulerText.room.string, selection: $room) {
                        Text(SchedulerText.allRooms.string).tag(String?.none)
                        ForEach(rooms, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                } label: { Text(room ?? SchedulerText.allRooms.string) }
                    .buttonStyle(.glass)
            }
            GlowTitle(key: "tab.scheduler").padding(.top, -controls.titleOverlap)
            TimelineView(.everyMinute) { status(board, now: $0.date) }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets())
    }

    private func status(_ board: ScheduleBoard, now: Date) -> some View {
        VStack(alignment: .leading) {
            if let next = board.next(after: now, calendar: .current) {
                Text(words.next(next, now: now)).font(.headline).wallpaperText()
            }
            Group {
                if let progress = center.progress {
                    Text(words.reading(progress))
                } else if let read = center.completedAt {
                    Text(words.readAge(read, now: now))
                }
                if (board.active + board.paused).contains(where: { !$0.editable }) {
                    Text(SchedulerText.viewOnlyNote.string)
                }
                if board.seemsAway { Text(SchedulerText.away.string) }
            }
            .font(.subheadline)
            .wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private func section(_ title: SchedulerText, _ rows: [ScheduleRow]) -> some View {
        if !rows.isEmpty {
            GlowSection {
                ForEach(rows) { line($0) }
            } header: { heading(title, count: rows.count) }
        }
    }

    @ViewBuilder
    private func unreadSection(_ unread: [UnreadMember]) -> some View {
        if !unread.isEmpty {
            GlowSection {
                ForEach(unread) { member in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(member.ownerName).lineLimit(1)
                            Text(words.unreadDetail(member)).font(.subheadline).foregroundStyle(.glassSubtext)
                        }
                        Spacer()
                        Button(SchedulerText.retry.string) { Task { await center.refresh(memberIDs: [member.id]) } }
                            .buttonStyle(.bordered)
                    }
                }
            } header: { heading(.unread, count: unread.count) }
        }
    }

    private func heading(_ title: SchedulerText, count: Int) -> some View {
        HStack {
            Text(title.string)
            Spacer()
            Text(count, format: .number)
        }
    }

    // MARK: - Row

    private func line(_ row: ScheduleRow) -> some View {
        HStack {
            Button { open(row) } label: { label(row) }.buttonStyle(.plain)
            if row.editable { trailing(row) } else {
                Text(SchedulerText.viewOnly.string).font(.subheadline).foregroundStyle(.glassSubtext)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if row.editable, !center.isBusy(row) {
                Button(SchedulerText.confirmDelete.string) { deleting = row }.tint(.red)
            }
        }
    }

    private func label(_ row: ScheduleRow) -> some View {
        VStack(alignment: .leading) {
            Text(words.time(row.time)).font(.title2)
            HStack {
                if let item = context.item(key: row.ownerID) {
                    Image(systemName: layout.icon(for: item)).accessibilityHidden(true)
                }
                Text(row.ownerName).lineLimit(1)
            }
            Text(words.detail(row)).font(.subheadline).foregroundStyle(.glassSubtext).lineLimit(2)
            let failed = center.failures(of: row)
            if !failed.isEmpty {
                Text(words.failure(failed, of: row)).font(.subheadline).foregroundStyle(Color.glow(.dangerText))
            }
            if center.isSlow(row) { Text(SchedulerText.stillWaiting.string).font(.subheadline) }
            if let note = words.note(row) {
                Label(note, systemImage: "exclamationmark.circle").font(.subheadline)
            }
        }
        .foregroundStyle(row.enabled ? Color.primary : .glassSubtext)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func trailing(_ row: ScheduleRow) -> some View {
        let busy = center.isBusy(row)
        return HStack {
            Toggle(SchedulerText.enabled(row.ownerName), isOn: Binding(
                get: { row.enabled }, set: { on in Task { await center.setEnabled(row, on) } }))
                .labelsHidden()
                .opacity(busy ? 0 : 1)
                .overlay { if busy { ProgressView() } }
            Menu {
                Button(SchedulerText.edit.string, systemImage: "pencil") { edit(row) }
                Button(SchedulerText.delete.string, systemImage: "trash", role: .destructive) { deleting = row }
            } label: {
                Image(systemName: "ellipsis").glowSquare(controls.roundSize).contentShape(Rectangle())
            }
            .accessibilityLabel(SchedulerText.more.string)
        }
        .disabled(busy)
    }

    // MARK: - Actions

    private func open(_ row: ScheduleRow) {
        if case .lights(let group)? = context.item(key: row.ownerID) {
            lightPage = .group(group.id)
        } else {
            path.append(row.ownerID)
        }
    }

    @ViewBuilder
    private func devicePage(_ key: String) -> some View {
        if case .device(let row)? = context.item(key: key), let model = context.deviceModel(row) {
            DeviceView(model: model, onHideFromHome: context.canHideFromHome(row)
                       ? { context.hiddenFromHome.hide(row.id); path.removeAll() } : nil)
                .toolbar(.visible, for: .navigationBar)
        }
    }

    private func edit(_ row: ScheduleRow) {
        if case .lights? = context.item(key: row.ownerID) { editingLight = row } else { editDevice(row) }
    }

    private func editDevice(_ row: ScheduleRow) {
        guard let target = row.targets.first, case .device(let device)? = context.item(key: row.ownerID),
              let controls = context.deviceModel(device)?.settableDatapoints else { return }
        Task {
            guard let stored = await schedules.stored(target.handle, memberID: target.memberID) else {
                // Shows it as not read, or the row leaves the list when the schedule is gone.
                await center.refresh(memberIDs: [target.memberID])
                return
            }
            editing = EditTarget(model: stored.model, actions: controls, item: stored.item)
        }
    }
}
