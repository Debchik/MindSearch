# MindSearch: local People MVP (macOS)

This branch retains the original Swift/llama.cpp search engine. The face stage uses YuNet + SFace in a separate Python/OpenCV CPU worker; the Mac app stays native SwiftUI. This is a **source-build developer preview**, not a signed standalone installer.

## Launch

Prerequisites: macOS 14+, full Xcode with a Swift 6.2+ toolchain, CMake, Python 3.11 or 3.12. Install missing command-line dependencies with Homebrew if needed (brew install cmake python@3.12). Run Xcode once and accept its license.

```sh
git clone https://github.com/Debchik/MindSearch.git
cd MindSearch
git checkout feature/people-mac-mvp
bash scripts/people-mac.sh
```

The script creates an isolated venv, checks SHA256 of both face models, builds the existing app, and launches it with separate settings and index in .dev/people-index. The semantic model is downloaded by the app (roughly 865 MB); face models total ~39 MB. Initial setup needs internet. The worker does not use the internet. Do not move the repository after setup; rerun the script if you do. Keep only one development instance running at a time.

1. In onboarding, opt into local face grouping only for media you have permission to process. Choose a small folder of photographs/videos first, or add another folder via the home screen.
2. The crawler admits files; the helper checks faces before normal semantic indexing. Once clustering finishes, answer the largest unknown group first while semantic indexing continues.
3. Enter a name, mark a stranger (retains vectors and removes the group from questions), or skip for 24 hours. New files match existing groups conservatively; remaining faces form new groups.
4. Manage people: rename, return to questions, restore an ignored group, select individual observations and move/split them, or merge groups. The Find button searches by the person's name.
5. Search a name alone, or `person:"Name" dancing` (also accepts a known name in a normal query). Video results rank visual frames near a face observation, not a guaranteed action by that person.
6. Pause the feature from the home screen; this stops new face processing and hides the People index. Existing data is retained. To erase the development index, quit the app and remove .dev/people-index (this also removes the normal search index); relaunch via the script.

## Engineering notes

- The worker reads only admitted files from index.sqlite, uses transactions and an independent file fingerprint checkpoint; deleted files cascade, renamed files retain IDs. Modified files are rescanned, so labels on replaced observations may need confirmation again.
- Initial DBSCAN uses bounded batches of 4,000 vectors, so a large collection can split a person across groups. Noise becomes singleton groups; group IDs are stable on subsequent scans. Centroids use manually reviewed examples for named/ignored groups. Thresholds are provisional.
- The priority is face-first, not fastest possible total index time: photo/video media is decoded twice in this development version. Video sampling is roughly every 3 seconds, capped at 1,200 frames. Short appearances can be missed. Pillow/HEIF and OpenCV codec support vary; failures are recorded, normal search continues after worker errors.
- Names are supplied locally by the user, not identified externally. An ignored group remains distinct; it is not a universal stranger category. SQLite stores face thumbnails and vectors without database-level encryption; the developer index folder is private to the local account. Do not share the index or logs.
- Scope: Mac developer run only. Existing Linux/Windows search behavior is not intentionally changed; the new People UI/worker is not ported or bundled for those platforms.
- Model inference, Apple Silicon/Intel build, TCC prompts, end-to-end UI and actual performance require a Mac test. No real-photo ground-truth quality claims.

## Tests

```sh
.dev/people-venv/bin/python scripts/people/test_worker.py
swift test --filter PeopleTests
```

Manual acceptance: add folder; verify face pass finishes before semantic backfill; label largest group; mark another stranger; edit individual observations, merge and restore; search by name before semantic index completes; then try a scene query; restart and confirm labels persist; add/remove/change a file and check the queue and search. Test only with a consented media library.

Models: OpenCV Zoo YuNet and SFace (SHA256 verified against Git LFS pointers). Review redistribution and dependency terms before shipping a commercial build.
