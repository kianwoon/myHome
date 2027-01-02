// baseline-guard:allow new source file, no prior baseline
// "Keep on" on the Mac. The user marks items on the iPhone or iPad; the list
// arrives with the sync (SceneSyncStores) and is never changed here. An off for
// a room or for everything leaves those items on, by the rule the iPhone uses.
import Foundation
import KeepOn

extension DeviceController {
    /// How the shared Keep on list names what a device belongs to: its light group, or the device itself.
    /// As on the iPhone, only a group of the Briturn cloud counts; a light without one goes by its own name.
    private func keepOnKey(_ device: Device) -> String {
        guard store.isBriturn(device) else { return sharedSceneCoding.targetKey(device.id) }
        let cloud = store.briturnCloudDevices[device.id]
        let group = (cloud == nil ? device.group : cloud?.groupName).flatMap { SceneStep.groupKey($0).isEmpty ? nil : $0 }
        return sharedSceneCoding.targetKey(SceneStep.groupTarget(group ?? device.name))
    }

    /// Splits the targets of an off for a room or for everything into what to switch and what stays on.
    /// An item stays on when any of its devices does.
    public func keepOnSelection<Item>(_ items: [Item], devices: (Item) -> [Device]) -> KeepOnSelection<Item> {
        KeepOn.select(items, key: { devices($0).map(keepOnKey).first(where: keepOn.contains) ?? "" }, keepOn: keepOn)
    }

    /// The ids in `targets` this request must leave on, by the latest list: only an off that has to follow it waits
    /// for the sync. A device the caller named itself is never one.
    func keptOnIDs(_ targets: [Device], for request: CommandRequest) async -> Set<String> {
        if case .single = request.resolution { return [] }
        guard !request.namesTargets else { return [] }
        let switchedOff = targets.filter { switchesOff(request.command, $0) }
        guard !switchedOff.isEmpty else { return [] }
        await sync?.latestForRequest()
        return Set(keepOnSelection(switchedOff, devices: { [$0] }).kept.map(\.id))
    }

    /// An off, or brightness 0 on a light.
    private func switchesOff(_ command: DeviceCommand, _ device: Device) -> Bool {
        command == .power(false) || (command == .level(Percent.range.lowerBound) && store.isBriturn(device))
    }
}
