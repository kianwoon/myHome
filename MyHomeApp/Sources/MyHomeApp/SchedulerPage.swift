// The Scheduler page: every device's own schedules in one list (docs/scheduler-design.md).
import HomeSchedules
import MyHomeCore
import SwiftUI

struct SchedulerPage: View {
    @EnvironmentObject private var store: DeviceStore
    @ObservedObject private var schedules = AppServices.shared.schedules
    @ObservedObject private var center = AppServices.shared.schedules.center
    @Binding var selectedID: String?
    let onSelect: () -> Void

    @State private var room: String?
    @State private var editing: EditTarget?
    @State private var deleting: ScheduleRow?

    private struct EditTarget: Identifiable {
        let device: Device
        let schedule: DeviceSchedule
        var id: String { device.id + schedule.id }
    }

    private let words = ScheduleWording()

    var body: some View {
        let owners = center.owners
        let board = ScheduleBoard(owners: owners, room: room)
        HomePageScroll {
            VStack(alignment: .leading, spacing: 18) {
                header(board, rooms: ScheduleBoard.rooms(owners))
                if board.isEmpty, center.completedAt != nil {
                    Text(SchedulerText.empty.string).homeWallpaperText()
                }
                section(SchedulerText.active.string, board.active)
                section(SchedulerText.paused.string, board.paused)
                unreadSection(board.unread)
            }
            .frame(maxWidth: CGFloat(MacTheme.look?.macPanel.schedulerMaxWidth ?? .infinity), alignment: .leading)
        }
        .task { await center.refresh() }
        .sheet(item: $editing) { AddScheduleSheet(device: $0.device, schedule: $0.schedule) }
        .confirmationDialog(SchedulerText.deleteTitle.string, isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { row in
            Button(SchedulerText.confirmDelete.string, role: .destructive) { Task { await center.remove(row) } }
        } message: { Text(words.deleteMessage($0)) }
    }

    // MARK: - Header

    private func header(_ board: ScheduleBoard, rooms: [String]) -> some View {
        TimelineView(.everyMinute) { context in
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    if let next = board.next(after: context.date, calendar: .current) {
                        Text(words.next(next, now: context.date)).font(.title3.weight(.semibold))
                    }
                    if let progress = center.progress {
                        Text(words.reading(progress))
                    } else if let read = center.completedAt {
                        Text(words.readAge(read, now: context.date))
                    }
                    if (board.active + board.paused).contains(where: { !$0.editable }) {
                        Text(SchedulerText.viewOnlyNote.string)
                    }
                    if board.seemsAway { Text(SchedulerText.away.string) }
                }
                .homeWallpaperText()
                Spacer()
                Picker(SchedulerText.room.string, selection: $room) {
                    Text(SchedulerText.allRooms.string).tag(String?.none)
                    ForEach(rooms, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .labelsHidden()
                .fixedSize()
                Button { Task { await center.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(center.progress != nil)
                    .help(SchedulerText.readAgain.string)
                    .accessibilityLabel(SchedulerText.readAgain.string)
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private func section(_ title: String, _ rows: [ScheduleRow]) -> some View {
        if !rows.isEmpty {
            box(title, count: rows.count) {
                ForEach(rows) { row in
                    HomeBoxRow(first: row.id == rows.first?.id, selected: selectedID == row.ownerID) { line(row) }
                }
            }
        }
    }

    @ViewBuilder
    private func unreadSection(_ unread: [UnreadMember]) -> some View {
        if !unread.isEmpty {
            box(SchedulerText.unread.string, count: unread.count) {
                ForEach(unread) { member in
                    HomeBoxRow(first: member.id == unread.first?.id) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(member.ownerName).lineLimit(1)
                                Text(words.unreadDetail(member)).font(.callout).foregroundStyle(.homeGlassSubtext)
                            }
                            Spacer()
                            Button(SchedulerText.retry.string) { Task { await center.refresh(memberIDs: [member.id]) } }
                        }
                    }
                }
            }
        }
    }

    private func box(_ title: String, count: Int, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HomeSectionHeader(title: title, detail: "\(count)")
                .font(.headline)
                .homeWallpaperText()
            VStack(spacing: 0) { rows() }.overviewCard(.background)
        }
    }

    // MARK: - Row

    private func line(_ row: ScheduleRow) -> some View {
        HStack(spacing: 12) {
            Button { open(row) } label: { words(of: row) }
                .buttonStyle(.plain)
                .help(SchedulerText.open(row.ownerName))
            if row.editable { controls(row) } else {
                Text(SchedulerText.viewOnly.string).font(.callout).foregroundStyle(.homeGlassSubtext)
            }
        }
        .contextMenu {
            Button(SchedulerText.open(row.ownerName)) { open(row) }
            if row.editable {
                Button(SchedulerText.edit.string) { edit(row) }
                Button(SchedulerText.delete.string, role: .destructive) { deleting = row }
            }
        }
    }

    private func words(of row: ScheduleRow) -> some View {
        HStack(spacing: 12) {
            Text(words.time(row.time)).font(.title3.weight(.semibold).monospacedDigit())
                .frame(minWidth: 76, alignment: .leading)
            Image(systemName: icon(row)).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.ownerName).lineLimit(1)
                Text(words.detail(row)).font(.callout).foregroundStyle(.homeGlassSubtext)
                let failed = center.failures(of: row)
                if !failed.isEmpty {
                    Text(words.failure(failed, of: row)).font(.callout).foregroundStyle(.red)
                }
                if let note = words.note(row) {
                    Label(note, systemImage: "exclamationmark.circle").font(.callout)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(row.enabled ? Color.primary : .homeGlassSubtext)
        .contentShape(Rectangle())
    }

    private func controls(_ row: ScheduleRow) -> some View {
        HStack(spacing: 10) {
            Toggle(SchedulerText.enabled(row.ownerName), isOn: Binding(get: { row.enabled }, set: { on in Task { await center.setEnabled(row, on) } }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            Button { edit(row) } label: { Image(systemName: "pencil") }
                .help(SchedulerText.edit.string)
            Button(role: .destructive) { deleting = row } label: { Image(systemName: "trash") }
                .help(SchedulerText.delete.string)
        }
        .buttonStyle(.borderless)
        .disabled(center.busyRows.contains(row.id))
    }

    // MARK: - Actions

    private func entry(_ row: ScheduleRow) -> HomeEntry? {
        HomeLayout.app.entries(store.devices).first { $0.id == row.ownerID }
    }

    private func icon(_ row: ScheduleRow) -> String {
        guard let entry = entry(row) else { return DeviceKind.unknown.iconName }
        return entry.isLight ? DeviceKind.light.iconName : (entry.device?.kind ?? .unknown).iconName
    }

    /// The device's own details panel, beside this list.
    private func open(_ row: ScheduleRow) {
        selectedID = row.ownerID
        onSelect()
    }

    /// Read first, so an edit starts from what is stored now. Without an answer the device is listed as not read.
    private func edit(_ row: ScheduleRow) {
        guard let target = row.targets.first, let device = entry(row)?.device else { return }
        Task {
            guard await center.refresh(memberIDs: [device.id]),
                  let schedule = schedules.tuya[device.id]?.first(where: { $0.id == target.handle }) else { return }
            editing = EditTarget(device: device, schedule: schedule)
        }
    }
}
