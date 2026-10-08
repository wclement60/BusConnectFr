import Foundation
// STATE
struct BusRoute { let networkId = "STAR" }
struct CitywayScheduleStop { let id:Int }
struct CitywayLineSchedule {
    let stops:[CitywayScheduleStop]
    let cells:[Int:Set<Int>]
    func cell(stop:CitywayScheduleStop,tripId:Int) -> Bool? { cells[stop.id]?.contains(tripId) == true ? true : nil }
    static func valid(_ id:Int) -> CitywayLineSchedule { .init(stops:[.init(id:0),.init(id:7)],cells:[0:[id],7:[id]]) }
}
struct FixtureError: LocalizedError { var errorDescription:String? { "Service GTFS temporairement indisponible" } }
actor GtfsLineScheduleService {
    static let shared = GtfsLineScheduleService()
    struct Request { let trip:String; let direction:Int; let date:Date }
    var requests:[Request] = []
    var pending:[Int:CheckedContinuation<CitywayLineSchedule?,Error>] = [:]
    var observers:[(Int,CheckedContinuation<Void,Never>)] = []
    func tripSchedule(networkId:String,tripId:String,direction:Int,directionName:String,date:Date) async throws -> CitywayLineSchedule? {
        let id=requests.count
        requests.append(.init(trip:tripId,direction:direction,date:date))
        return try await withCheckedThrowingContinuation { continuation in
            pending[id]=continuation
            var remaining:[(Int,CheckedContinuation<Void,Never>)] = []
            for (count,waiter) in observers {
                if requests.count >= count { waiter.resume() } else { remaining.append((count,waiter)) }
            }
            observers=remaining
        }
    }
    func waitForCount(_ count:Int) async {
        if requests.count >= count { return }
        await withCheckedContinuation { observers.append((count,$0)) }
    }
    func complete(_ index:Int,_ value:CitywayLineSchedule?) { pending.removeValue(forKey:index)!.resume(returning:value) }
    func fail(_ index:Int,_ error:Error) { pending.removeValue(forKey:index)!.resume(throwing:error) }
    func count() -> Int { requests.count }
}
@MainActor final class Model {
    struct Trip { let id:Int }
    let route = BusRoute()
    var sourceVersion=0
    var gtfsHydrationGeneration=0
    var scheduleLoadGeneration=1
    var tripHydrationState:LineScheduleTripHydrationState = .idle
    var gtfsTripIdByInt=[1:"trip:1",2:"trip:2"]
    var gtfsTripTimesCache:[String:CitywayLineSchedule] = [:]
    var currentTrip:Trip? = Trip(id:1)
    var selectedDate = Calendar.current.startOfDay(for:Date(timeIntervalSince1970:1_790_200_000))
    var gtfsServiceDateByInt: [Int:Date] = [:]
    var currentServiceDate: Date { currentTrip.flatMap { gtfsServiceDateByInt[$0.id] } ?? selectedDate }
    func gtfsHydrationCacheKey(tripId:Int,rawTripId:String,direction:Int) -> String {
        let formatter=DateFormatter();formatter.dateFormat="yyyy-MM-dd"
        return "\(formatter.string(from:gtfsServiceDateByInt[tripId] ?? selectedDate))|\(direction)|\(rawTripId)"
    }
    var citywayDirection=1
    var activeDirectionName="Gares"
    var loadedDayKey:String?="2026-10-05"
    var calendar=Calendar.current
    var isLoading=false
    var prefersCitywayDelays=false
    var applied:CitywayLineSchedule?
    var applyCount=0
    var fullLoadCount=0
    var timelineStops:[CitywayScheduleStop] {
        guard let currentTrip,let applied else { return [] }
        return applied.stops.filter { applied.cell(stop:$0,tripId:currentTrip.id) != nil }
    }
    func applyGtfsTripSchedule(_ value:CitywayLineSchedule) { applied=value;applyCount+=1 }
    func enrichGtfsSchedule(_ value:CitywayLineSchedule) async -> CitywayLineSchedule { value }
    var pauseConnections=false
    var connectionsStarted=0
    var connectionsApplied=0
    var connectionContinuation:CheckedContinuation<Void,Never>?
    var realtimeStarts=0
    func loadGtfsConnections(for stops:[CitywayScheduleStop], isCurrent:@MainActor @Sendable ()->Bool) async {
        guard isCurrent() else { return }
        connectionsStarted+=1
        if pauseConnections { await withCheckedContinuation { connectionContinuation=$0 } }
        guard isCurrent() else { return }
        connectionsApplied+=1
    }
    func prefetchNeighborGtfsTrips() { }
    func refreshGtfsTripRealtime() async { realtimeStarts+=1 }
    func load(force:Bool) async { fullLoadCount+=1 }
    // PRODUCTION
}
@main struct Tests {
    @MainActor static func main() async {
        var checks=0
        func check(_ value:Bool,_ message:String) { precondition(value,message);checks+=1 }
        func model() -> Model { let vm=Model();vm.usesGtfsSource=true;return vm }
        func start(_ vm:Model) async -> (Task<Void,Never>,Int) {
            let index=await GtfsLineScheduleService.shared.count()
            let task=Task { await vm.hydrateCurrentTripStopTimes() }
            await GtfsLineScheduleService.shared.waitForCount(index+1)
            return (task,index)
        }
        func waitUntil(_ predicate:()->Bool, _ failure:String = "Task did not reach expected state") async {
            for _ in 0..<10_000 { if predicate() { return }; await Task.yield() }
            preconditionFailure(failure)
        }

        let same=model();let (slow,s0)=await start(same)
        check(same.tripHydrationState.isLoading,"Actual detail request owns loading state")
        let version=same.sourceVersion
        same.usesCitywayVehicles=false; same.usesGtfsSource=true
        check(same.sourceVersion==version,"Late false-to-false vehicle assignment does not invalidate source")
        await GtfsLineScheduleService.shared.complete(s0,.valid(1));await slow.value
        check(same.applyCount==1 && same.timelineStops.count==2,"Slow detail survives late redundant source assignment")
        check(!same.tripHydrationState.isLoading && same.tripHydrationState.message==nil,"Successful hydration reaches terminal state")

        let changed=model();let (oldSource,s1)=await start(changed)
        changed.usesCitywayVehicles=true
        check(!changed.tripHydrationState.isLoading,"Real source change invalidates loading immediately")
        await GtfsLineScheduleService.shared.complete(s1,.valid(1));await oldSource.value
        check(changed.applyCount==0,"Real source change cannot apply old GTFS detail")
        changed.usesCitywayVehicles=false
        let (newSource,s2)=await start(changed)
        await GtfsLineScheduleService.shared.complete(s2,.valid(1));await newSource.value
        check(changed.applyCount==1,"New source owner can load after previous invalidation")

        let empty=model();let (nilTask,s3)=await start(empty)
        await GtfsLineScheduleService.shared.complete(s3,nil);await nilTask.value
        check(!empty.tripHydrationState.isLoading && empty.tripHydrationState.message != nil,"Nil schedule ends loading with retryable message")
        let retryIndex=await GtfsLineScheduleService.shared.count()
        let retry=Task { await empty.retryCurrentTripSchedule() }
        await GtfsLineScheduleService.shared.waitForCount(retryIndex+1)
        check(empty.tripHydrationState.message==nil && empty.tripHydrationState.isLoading,"Retry clears terminal error while a real request runs")
        await GtfsLineScheduleService.shared.complete(retryIndex,.valid(1));await retry.value
        check(empty.applyCount==1 && empty.fullLoadCount==0,"Retry hydrates only current known trip")
        for invalid in [CitywayLineSchedule(stops:[],cells:[:]),CitywayLineSchedule(stops:[.init(id:0)],cells:[:]),CitywayLineSchedule.valid(2)] {
            let vm=model();let (task,index)=await start(vm)
            await GtfsLineScheduleService.shared.complete(index,invalid);await task.value
            check(vm.applyCount==0 && vm.tripHydrationState.message != nil && !vm.tripHydrationState.isLoading,"Empty or wrong-trip cells cannot become an endless spinner")
        }
        let failed=model();let (errorTask,s4)=await start(failed)
        await GtfsLineScheduleService.shared.fail(s4,FixtureError());await errorTask.value
        check(failed.tripHydrationState.message==FixtureError().localizedDescription && !failed.tripHydrationState.isLoading,"Failure becomes terminal with explanatory message")

        let rapid=model();let (first,r0)=await start(rapid)
        rapid.currentTrip = .init(id:2)
        let (second,r1)=await start(rapid)
        await GtfsLineScheduleService.shared.complete(r0,.valid(1));await first.value
        check(rapid.applyCount==0 && rapid.tripHydrationState.isLoading,"Older completed task cannot stop the new trip spinner")
        await GtfsLineScheduleService.shared.complete(r1,.valid(2));await second.value
        check(rapid.applyCount==1 && rapid.timelineStops.count==2 && !rapid.tripHydrationState.isLoading,"Latest trip response owns the displayed schedule")
        let reversed=model();let (older,o0)=await start(reversed)
        reversed.currentTrip = .init(id:2)
        let (newer,o1)=await start(reversed)
        await GtfsLineScheduleService.shared.complete(o1,.valid(2));await newer.value
        await GtfsLineScheduleService.shared.fail(o0,FixtureError());await older.value
        check(reversed.applyCount==1 && reversed.tripHydrationState.message==nil,"Late old failure cannot replace newer successful schedule")

        let cancelled=model();let (obsolete,c0)=await start(cancelled)
        let (latest,c1)=await start(cancelled)
        latest.cancel()
        await waitUntil { !cancelled.tripHydrationState.isLoading }
        check(cancelled.tripHydrationState.message==nil,"Latest task cancellation clears spinner without inventing network error")
        await GtfsLineScheduleService.shared.complete(c0,.valid(1));await obsolete.value
        check(cancelled.applyCount==0 && !cancelled.tripHydrationState.isLoading,"Obsolete response cannot revive cancelled latest request without successor")
        await GtfsLineScheduleService.shared.complete(c1,.valid(1));await latest.value
        check(cancelled.applyCount==0,"Transport ignoring cancellation still cannot publish cancelled response")
        let cancelError=model();let (cancelTask,c2)=await start(cancelError)
        await GtfsLineScheduleService.shared.fail(c2,CancellationError());await cancelTask.value
        check(cancelError.tripHydrationState == .idle,"Transport cancellation terminates loading cleanly")

        let queued=model();let (valid,q0)=await start(queued)
        let cancelledEntrant=Task { withUnsafeCurrentTask { $0?.cancel() }; await queued.hydrateCurrentTripStopTimes() }
        await cancelledEntrant.value
        await GtfsLineScheduleService.shared.complete(q0,.valid(1));await valid.value
        check(queued.applyCount==1,"Already cancelled entrant cannot invalidate active valid request")
        for mutation in [0,1,2] {
            let vm=model();let (task,index)=await start(vm)
            if mutation==0 { vm.selectedDate.addTimeInterval(86400) }
            else if mutation==1 { vm.citywayDirection=2 }
            else { vm.scheduleLoadGeneration+=1 }
            await GtfsLineScheduleService.shared.complete(index,.valid(1));await task.value
            check(vm.applyCount==0 && !vm.tripHydrationState.isLoading,"Day/direction/publication guard drops old response without leaving loading active")
        }
        let missing=model();missing.gtfsTripIdByInt=[:]
        await missing.hydrateCurrentTripStopTimes()
        check(missing.tripHydrationState.message != nil && !missing.tripHydrationState.isLoading,"Missing mapping is terminal")
        await missing.retryCurrentTripSchedule()
        check(missing.fullLoadCount==1,"Retry missing identity reloads catalogue instead of guessing another trip")
        let paused=model();let (beforeClose,p0)=await start(paused)
        paused.invalidateTripHydration()
        await GtfsLineScheduleService.shared.complete(p0,.valid(1));await beforeClose.value
        let resumeIndex=await GtfsLineScheduleService.shared.count()
        let resume=Task { await paused.resumeTripScheduleIfNeeded() }
        await GtfsLineScheduleService.shared.waitForCount(resumeIndex+1)
        await GtfsLineScheduleService.shared.complete(resumeIndex,.valid(1));await resume.value
        check(paused.applyCount==1,"Returning to empty retained screen resumes cancelled hydration")
        let cache=model();cache.gtfsTripTimesCache[cache.gtfsHydrationCacheKey(tripId:1,rawTripId:"trip:1",direction:1)] = .valid(1)
        let beforeCache=await GtfsLineScheduleService.shared.count()
        await cache.hydrateCurrentTripStopTimes()
        let afterCache=await GtfsLineScheduleService.shared.count()
        check(cache.applyCount==1 && !cache.tripHydrationState.isLoading && afterCache==beforeCache,"Warm cached trip is a terminal success without a transport request")
        let priority=model();priority.pauseConnections=true
        let (priorityTask,pr0)=await start(priority)
        await GtfsLineScheduleService.shared.complete(pr0,.valid(1))
        await waitUntil({ priority.connectionsStarted==1 && priority.realtimeStarts==1 }, "Realtime did not start while connections remained pending")
        check(priority.realtimeStarts==1 && priority.connectionsApplied==0,"Fresh schedule requests realtime before slow connections complete")
        check(priority.timelineStops.count==2 && !priority.tripHydrationState.isLoading,"Visible timetable does not wait for ancillary connection request")
        priority.connectionContinuation?.resume();priority.connectionContinuation=nil
        await priorityTask.value
        check(priority.connectionsApplied==1,"Connections still complete after first realtime request")
        let warm=model();warm.pauseConnections=true
        warm.gtfsTripTimesCache[warm.gtfsHydrationCacheKey(tripId:1,rawTripId:"trip:1",direction:1)] = .valid(1)
        let warmTask=Task { await warm.hydrateCurrentTripStopTimes() }
        await waitUntil { warm.connectionsStarted==1 && warm.realtimeStarts==1 }
        check(warm.realtimeStarts==1 && warm.connectionsApplied==0,"Cached schedule also refreshes realtime without awaiting connections")
        warm.currentTrip = .init(id:2)
        warm.connectionContinuation?.resume();warm.connectionContinuation=nil
        await warmTask.value
        check(warm.connectionsApplied==0,"Slow previous-trip connections cannot publish after selection changes")
        let cancelledConnections=model();cancelledConnections.pauseConnections=true
        let (connectionsTask,pr1)=await start(cancelledConnections)
        await GtfsLineScheduleService.shared.complete(pr1,.valid(1))
        await waitUntil { cancelledConnections.connectionsStarted==1 && cancelledConnections.realtimeStarts==1 }
        connectionsTask.cancel()
        cancelledConnections.connectionContinuation?.resume();cancelledConnections.connectionContinuation=nil
        await connectionsTask.value
        check(cancelledConnections.connectionsApplied==0 && !cancelledConnections.tripHydrationState.isLoading,"Structured ancillary task honors parent cancellation")
        print("PASS \(checks) deterministic line hydration checks")
    }
}
