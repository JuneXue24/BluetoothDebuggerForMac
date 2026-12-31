# v1.5.1 partial stabilization preview
Actual environment: Linux; no Apple SDK. No Mac compile, signing, rendering, or hardware test. Portable tests multi, reliability (52), GATT (51), workspace, stability and portable protocol passed; see TestResults/v151-*.txt.

| Task | Status |
|---|---|
|1 SDK compile|Blocked|
|2 Included Services|Not implemented|
|3 Descriptor write|Not implemented|
|4 SIG UUID|Expanded curated subset, not full database|
|5 Window isolation|Partial: batch IDs independent, shared app state remains|
|6 Resource control|Existing limits retained; no new performance validation|
|7 Replay|Snapshot timeline scrubbing, not timed disk playback|
|8 Terminal persistence|Not implemented; existing optional journal retained|
|9 Batch history|Bounded in-memory history, not persistent|
|10 Result matrix|Message ID callback linkage; Mac integration unverified|
|11 Safe retry|Existing unsubmitted retry retained; no new retry implementation|
|12 Cancel|Existing task cancellation retained; unsubmitted receipts marked terminal|
|13 Layout|Not implemented|
|14 Shortcut conflicts|Not implemented|
|15 Glass windows|Existing design retained, not validated|
|16 Accessibility|Timeline label added; full audit not done|
|17 Integration|Not added|
|18 Concurrent/exception regression|Portable receipt monotonicity and 1000-target model, not concurrent hardware test|
|19 Historical tests|All six portable scripts passed; Mac-only tests not run|
|20 Docs/package|Updated|
