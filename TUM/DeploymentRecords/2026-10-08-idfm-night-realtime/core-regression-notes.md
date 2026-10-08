# Published GTFS: civil day versus operating day

The public N12 response recorded at 2026-10-07T23:53:38Z already contained 46 fresh forecasts for IDFM:stif:local-264587-C01420-72023, operating day 2026-10-07. Its independent immutable GTFS timetable starts at 25:37 on that operating day (01:37 on October 8). Sequences 10 and 11 were predicted eight minutes late. Joining these forecasts against operating day October 8 correctly rejected them; the screen was supplying its civil date instead of the selected course’s operating date.

The recorded fixture is Tests/Fixtures/idfm-published-n12-overnight-2026-10-08.json. It preserves raw public trip/stop IDs, sequences, clocks and source timestamps. No private information or provider credentials are included.

## Core correction

- `AvailableTrip` retains an optional operating date and a dated schedule identity separate from the raw GTFS trip ID.
- `GTFSAppDataService.civilTrips` loads two cached, version-pinned operating-day calendars, filters actual intervals against the selected civil day in the feed timezone, and retains both occurrences when a recurring raw trip ID appears on both days. `trips(date:)` keeps its original exact operating-day semantics for calendar and realtime validation.
- `GtfsLineScheduleService` uses the dated identity for timeline integer IDs and hydration, exposes the operating date per displayed trip, and omits ambiguous entries from its legacy raw-ID-only lookup.
- Forecast-backed positions carry the verified `gtfsServiceDay`; it cannot be injected via decoding unrelated vehicle JSON.
- The hydration regression exposed a second defect: raw stop sequences zero and one both became timeline cell key one, overwriting the first cell. Published GTFS now carries the original `gtfsSequence` independently of the one-based display order. Legacy Cityway/SQL mapping remains unchanged.
- The realtime adapter’s strict trip, route, operating-day, stop and visit-sequence checks are unchanged. No nearest-clock or destination-based matching was introduced.

## Validation

Run in Europe/Paris and America/Los_Angeles:

- `Tests/run_gtfs_app_data_service_tests.py`: actual adapter HTTP pagination/cache/version tests plus overnight civil selection, two occurrences of one raw trip ID, and 23/25-hour DST windows.
- `Tests/run_gtfs_civil_schedule_tests.py`: actual published loader and trip hydration, separate dated hashes, ambiguous raw mapping refusal, raw sequences 0/1/5 and independent cells.
- `Tests/run_idfm_published_positions_tests.py`: 32 checks per timezone including source operating day on forecast-backed positions.
- `Tests/run_idfm_published_gtfs_realtime_tests.py`: 83 checks per timezone, including UI snapshot getters after their operating-day integration; real recorded N12 produces 46 exact forecasts on October 7 and none on October 8 or after expiry. The final UI-integrated harness also verifies that civil October 8 retains an explicitly selected October 7 service, and rejects switching to the October 8 occurrence.

Core fixes require a new iOS build, not a VPS reimport or server deployment. UI integration/build/simulator verification is recorded by the parent task.
