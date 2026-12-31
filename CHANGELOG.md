# Changelog

## [0.100.0](https://github.com/inkatze/planwright/compare/v0.99.0...v0.100.0) (2026-12-31)


### Features

* **core:** the request ledger, generated handovers and waiting workers ([#1391](https://github.com/inkatze/planwright/issues/1391)) ([9572d39](https://github.com/inkatze/planwright/commit/9572d390356c4c0c134b822edb11b2407eea0597))
* **fleet:** a repository can name its one full suite command for workers ([#1384](https://github.com/inkatze/planwright/issues/1384)) ([3379d0a](https://github.com/inkatze/planwright/commit/3379d0a58453477f929cdbe7c342242a6b83875a))
* **mission-control:** one source of bot-review evidence for both ready checks ([#1381](https://github.com/inkatze/planwright/issues/1381)) ([a324239](https://github.com/inkatze/planwright/commit/a3242396c2ba92a1ff5782f6dbda2da8ffaf5162))


### Bug Fixes

* **mission-control:** retiring a tmux session closes only what belongs to it ([#1316](https://github.com/inkatze/planwright/issues/1316)) ([8ba3b7f](https://github.com/inkatze/planwright/commit/8ba3b7f3c652ace188147a569f626dbfb383d74a))

## [0.99.0](https://github.com/inkatze/planwright/compare/v0.98.0...v0.99.0) (2026-12-30)


### Features

* **core:** make the question check ready for its trial ([#1389](https://github.com/inkatze/planwright/issues/1389)) ([1eae627](https://github.com/inkatze/planwright/commit/1eae627b54091285741cfa4467d372a5b1c6093e))
* **core:** one launch check, model tiers, and two pull request rules ([#1363](https://github.com/inkatze/planwright/issues/1363)) ([3a1f23f](https://github.com/inkatze/planwright/commit/3a1f23fe59737cf93b1531fd4c5895b2273264a2))
* **core:** record the operator's answers and approvals ([#1357](https://github.com/inkatze/planwright/issues/1357)) ([20e4fda](https://github.com/inkatze/planwright/commit/20e4fda555c2dc0232e2430d90f8c8bd1d87e19a))
* **core:** the core writes the mission-control panel's lines ([#1383](https://github.com/inkatze/planwright/issues/1383)) ([c131c18](https://github.com/inkatze/planwright/commit/c131c18aef0e9dbe76ddcd2051993210470f8bf4))
* **fleet:** read whether a session used processor time ([#1377](https://github.com/inkatze/planwright/issues/1377)) ([ca68354](https://github.com/inkatze/planwright/commit/ca683543d09595f26e7158ce3829e3d0553fd8a8))
* **orchestrate:** a task that only waits for an answer holds no place ([#1382](https://github.com/inkatze/planwright/issues/1382)) ([92c9210](https://github.com/inkatze/planwright/commit/92c92109eb60c62140bf3a40f6946cfa34eed816))


### Bug Fixes

* **core:** an ended worker stops cleanly on macOS; steadier tests ([#1371](https://github.com/inkatze/planwright/issues/1371)) ([ce3fca2](https://github.com/inkatze/planwright/commit/ce3fca22ebfc0e081fc1555353bd3d169d67b680))
* **core:** the worker list follows the fleet home and a clock set back ([#1387](https://github.com/inkatze/planwright/issues/1387)) ([a3533a9](https://github.com/inkatze/planwright/commit/a3533a97346ff1932bf3ec80b9868ef4dd571b33))
* **guards:** scripts that run what they are given go to the prompt ([#1367](https://github.com/inkatze/planwright/issues/1367)) ([e0d9975](https://github.com/inkatze/planwright/commit/e0d9975c60d2a012e96f7d4d149406f137ecdfc7))
* **guards:** the comparison's repository script goes to the prompt ([#1379](https://github.com/inkatze/planwright/issues/1379)) ([e37e5cc](https://github.com/inkatze/planwright/commit/e37e5cc3b1b5c75d68bcc723ecf305124225955e))
* **mission-control:** each step of a plan starts under its own session name ([#1349](https://github.com/inkatze/planwright/issues/1349)) ([e567b50](https://github.com/inkatze/planwright/commit/e567b50bcd3e6695cc7d61e3708f600038e8418d))
* **tower:** flight briefs print plain paths, and quoted lint directives no longer fail a record ([#1378](https://github.com/inkatze/planwright/issues/1378)) ([a4c55a0](https://github.com/inkatze/planwright/commit/a4c55a00bb9ff679bcf93e2ce200cd05a9f2dad7))
* **usage:** a session the usage loop starts outlives the loop on macOS ([#1392](https://github.com/inkatze/planwright/issues/1392)) ([061ff45](https://github.com/inkatze/planwright/commit/061ff452f44ba98ff310baec1ceeab03a77addaa))


### Performance Improvements

* **sessions:** look at each worktree once in a collection pass ([#1385](https://github.com/inkatze/planwright/issues/1385)) ([8717dfb](https://github.com/inkatze/planwright/commit/8717dfb6d9524a2ebe9ff60089a030776a68aeb0))

## [0.98.0](https://github.com/inkatze/planwright/compare/v0.97.0...v0.98.0) (2026-12-26)


### Features

* **core:** a switch's trial restarts when its check changes and sets unread calls apart ([#1339](https://github.com/inkatze/planwright/issues/1339)) ([21fd2bb](https://github.com/inkatze/planwright/commit/21fd2bbdff640d8301406694938682b4ec60ffb2))
* **core:** the review loop's trial sets its intended differences apart ([#1365](https://github.com/inkatze/planwright/issues/1365)) ([a62fc99](https://github.com/inkatze/planwright/commit/a62fc99cf898fc6349d7c8973faffdadb0a03fe2))
* **core:** the step machine's trial counts each completion once ([#1362](https://github.com/inkatze/planwright/issues/1362)) ([f27fbf7](https://github.com/inkatze/planwright/commit/f27fbf75ac5829f990c461f5195d144a69f39c32))


### Bug Fixes

* **ci:** divide runner speed out of the average test-time check ([#1355](https://github.com/inkatze/planwright/issues/1355)) ([fa8e2fd](https://github.com/inkatze/planwright/commit/fa8e2fdcd0610a57d94adae3a482db276aa8b758))
* **fleet:** end and retry a worker launch that hangs before its session starts ([#1358](https://github.com/inkatze/planwright/issues/1358)) ([6015e52](https://github.com/inkatze/planwright/commit/6015e52d6edee63cbe47f60c3b933e15ca8f370c))
* **mission-control:** a rescheduled follow-up goes off again ([#1360](https://github.com/inkatze/planwright/issues/1360)) ([40402ac](https://github.com/inkatze/planwright/commit/40402aca8a413ab89d09f740e9bf54ee34c2fecd))
* **mission-control:** prompt arrivals no longer pile up ([#1356](https://github.com/inkatze/planwright/issues/1356)) ([390218b](https://github.com/inkatze/planwright/commit/390218b042da6e5539059dcf80652997e35ee507))
* **offload:** only offer rungs a free-form request can be sent to ([#1331](https://github.com/inkatze/planwright/issues/1331)) ([5bf4858](https://github.com/inkatze/planwright/commit/5bf4858b374460417b928819a0fa979365284a03))
* **orchestrate:** a step runs the task its launch brief names ([#1361](https://github.com/inkatze/planwright/issues/1361)) ([bd4b95a](https://github.com/inkatze/planwright/commit/bd4b95a0d0fe7f073a4ddce911af086ca2219e38))

## [0.97.0](https://github.com/inkatze/planwright/compare/v0.96.0...v0.97.0) (2026-12-24)


### Features

* **core:** sessions, events and locks in the core's store ([#1336](https://github.com/inkatze/planwright/issues/1336)) ([4ddc032](https://github.com/inkatze/planwright/commit/4ddc032ac62d94ba3759632c62889a2e453546ce))
* **mission-control:** a prompt waiting on another host wakes its launcher ([#1344](https://github.com/inkatze/planwright/issues/1344)) ([d965406](https://github.com/inkatze/planwright/commit/d9654060b16e7fdf88c2fd9041014cdb73a7aba2))


### Bug Fixes

* **core:** log a very large refused question as a fixed note ([#1343](https://github.com/inkatze/planwright/issues/1343)) ([6ec9153](https://github.com/inkatze/planwright/commit/6ec915336c838ec6a9d140dd4f796870e4c15fbf))
* **fleet:** a large answer reaches a worker on macOS, and a stuck one ends ([#1345](https://github.com/inkatze/planwright/issues/1345)) ([e1cc480](https://github.com/inkatze/planwright/commit/e1cc480b1f14bb1ca16fdb01fea603266162a6db))
* **orchestrate:** the task picker stops offering finished and waiting tasks ([#1342](https://github.com/inkatze/planwright/issues/1342)) ([a78f9b7](https://github.com/inkatze/planwright/commit/a78f9b71ac05b593e45a4088f826d484fb34bacb))
* **scripts:** parse only stdout from gh ([#1340](https://github.com/inkatze/planwright/issues/1340)) ([3e7ec53](https://github.com/inkatze/planwright/commit/3e7ec53d24b2f14c3ce282f1041121c08cd3baf0))

## [0.96.0](https://github.com/inkatze/planwright/compare/v0.95.0...v0.96.0) (2026-12-23)


### Features

* **core:** a switch turns on only for the version that was tested ([#1324](https://github.com/inkatze/planwright/issues/1324)) ([b2dfd35](https://github.com/inkatze/planwright/commit/b2dfd35d572c4cd5b1344d132c7d3cce6a1f0790))
* **core:** a trial restarts on its check's own code, not on a release ([#1310](https://github.com/inkatze/planwright/issues/1310)) ([b480963](https://github.com/inkatze/planwright/commit/b48096397ddde931843ecd94d5df2b03632423a6))
* **core:** deliver and escalate prompts from a per-user daemon ([#1319](https://github.com/inkatze/planwright/issues/1319)) ([bdee787](https://github.com/inkatze/planwright/commit/bdee787a4e14ce5ac0f7a90f83b9b09f536d60ac))
* **core:** the engine, the prompts table and the supervisor in the core ([#1298](https://github.com/inkatze/planwright/issues/1298)) ([7c57438](https://github.com/inkatze/planwright/commit/7c57438ae0c6737eddc5c6c83392e4e2bd985b7f))
* **execute-task:** catch a migration a parallel unit silently skipped ([#1321](https://github.com/inkatze/planwright/issues/1321)) ([dd5ec52](https://github.com/inkatze/planwright/commit/dd5ec528e68ee9fbb2d6fd2db18c39f8ef6cf9ef))
* **mission-control:** a worker can be launched on another host ([#1322](https://github.com/inkatze/planwright/issues/1322)) ([08b40f9](https://github.com/inkatze/planwright/commit/08b40f9eec114a913f383724111901fcbc57d1ec))


### Bug Fixes

* a true step start that falls on a whole minute is accepted ([#1318](https://github.com/inkatze/planwright/issues/1318)) ([77dea54](https://github.com/inkatze/planwright/commit/77dea543015aeeaaac0d0700cc004ae3b5762a62))
* **core:** masking of adjacent secrets, and a stable reason for one command ([#1315](https://github.com/inkatze/planwright/issues/1315)) ([69930ca](https://github.com/inkatze/planwright/commit/69930ca8b0def06a248e208ce4074a67c3994b6c))
* **core:** the live-switch check knows service mode ([#1334](https://github.com/inkatze/planwright/issues/1334)) ([de7ffba](https://github.com/inkatze/planwright/commit/de7ffba44edeecafbd58b77c1f27b24455927430))
* **flight:** a record with long quoted lines passes a line-length lint ([#1332](https://github.com/inkatze/planwright/issues/1332)) ([8b923ec](https://github.com/inkatze/planwright/commit/8b923eca96b504f659b39af3f0c6bcddc9541e3d))
* **guards:** lines are read more strictly before a command is approved ([#1335](https://github.com/inkatze/planwright/issues/1335)) ([6a5915b](https://github.com/inkatze/planwright/commit/6a5915bbb1f3aba0b04d34388e9bce573edc4bfe))
* **mission-control:** a hung wake no longer holds up the runner ([#1328](https://github.com/inkatze/planwright/issues/1328)) ([b3b4c5c](https://github.com/inkatze/planwright/commit/b3b4c5c7cbbfd0ccfe8459502334ccb3c552fad4))
* **mission-control:** a runner told to stop always stops ([#1320](https://github.com/inkatze/planwright/issues/1320)) ([ed3420c](https://github.com/inkatze/planwright/commit/ed3420c6e95f5b9a30907c8e976223e02e27b051))
* **mission-control:** wake mission control for every worker prompt ([#1314](https://github.com/inkatze/planwright/issues/1314)) ([d280902](https://github.com/inkatze/planwright/commit/d28090286e537a0645077785782be755789d827a))
* **offload:** offloaded sessions no longer show suggested prompts that read as typed input ([#1311](https://github.com/inkatze/planwright/issues/1311)) ([0642e1b](https://github.com/inkatze/planwright/commit/0642e1b06f6286fb28738fee081861511bce9d79))
* **skills:** commit a task's work with two plain commands ([#1337](https://github.com/inkatze/planwright/issues/1337)) ([27ff230](https://github.com/inkatze/planwright/commit/27ff23093e6331553d45788b29060a3bf9f049c0))


### Performance Improvements

* **mission-control:** listing and pruning events costs far less ([#1326](https://github.com/inkatze/planwright/issues/1326)) ([103c547](https://github.com/inkatze/planwright/commit/103c547e243344839d9e390725c7cc7214efa86c))
* **mission-control:** one panel digest starts 103 programs instead of 287 ([#1330](https://github.com/inkatze/planwright/issues/1330)) ([aa9b3e2](https://github.com/inkatze/planwright/commit/aa9b3e203b3560f86c6af057fe68468c513aca5e))

## [0.95.0](https://github.com/inkatze/planwright/compare/v0.94.0...v0.95.0) (2026-12-21)


### Features

* **core:** a planwright live-switch command turns a slice on after a clean trial ([#1293](https://github.com/inkatze/planwright/issues/1293)) ([9818555](https://github.com/inkatze/planwright/commit/9818555c888b9e19fa9e3be799f7d0c2fcaf58f9))
* **core:** readiness computed once for every unit kind, merged dark ([#1299](https://github.com/inkatze/planwright/issues/1299)) ([264c776](https://github.com/inkatze/planwright/commit/264c7769f4e9eab8b1754ba7732eb9e5af539770))
* **core:** review loops sized to the diff and stopped by the core ([#1300](https://github.com/inkatze/planwright/issues/1300)) ([ccec6e8](https://github.com/inkatze/planwright/commit/ccec6e848493eceaaa3eb17c5df1ae5ae1523efa))
* **core:** sandbox profile in shadow, an off-by-default sandboxed launch, and brokered step records ([#1304](https://github.com/inkatze/planwright/issues/1304)) ([90f6b3a](https://github.com/inkatze/planwright/commit/90f6b3a7cf8417c923833cdee4e15923500e9988))
* **core:** sandboxed worker profile and parser tier, merged dark ([#1285](https://github.com/inkatze/planwright/issues/1285)) ([b43fc46](https://github.com/inkatze/planwright/commit/b43fc4634b8524423a744dd190a81a76414b84fd))
* **core:** the step state machine and records stamped by the core ([#1284](https://github.com/inkatze/planwright/issues/1284)) ([d54c833](https://github.com/inkatze/planwright/commit/d54c833e059be99c6428fb1d09bf639999967093))


### Bug Fixes

* **bounded-run:** macOS test shards no longer die of SIGHUP when a file ends ([#1308](https://github.com/inkatze/planwright/issues/1308)) ([ffbedcc](https://github.com/inkatze/planwright/commit/ffbedcceaae206c4ee011b530e0ef70db5212f63))
* **core:** the hook speed check allows for load on a shared runner ([#1296](https://github.com/inkatze/planwright/issues/1296)) ([a2ee67a](https://github.com/inkatze/planwright/commit/a2ee67aabd260f9f8808362d0918d3b17b670a15))
* **fleet:** a worker answer no longer hangs on an unread input pipe ([#1303](https://github.com/inkatze/planwright/issues/1303)) ([a1f0757](https://github.com/inkatze/planwright/commit/a1f0757cbef65405663d22ef1f9355b223b2b09e))
* **guard-wiring:** the test and guard agree with newer mise on the Mac host ([#1305](https://github.com/inkatze/planwright/issues/1305)) ([83dc246](https://github.com/inkatze/planwright/commit/83dc246f66996b8d1dd5c1734a046215c06ab814))
* **inception:** the secret screen reads staged files gitleaks would skip or see converted ([#1295](https://github.com/inkatze/planwright/issues/1295)) ([fbe1d20](https://github.com/inkatze/planwright/commit/fbe1d20f93139b3352c99ee037272cfb5f797b76))
* **merge:** base-sync keeps main's files as main has them, and in-session /polish records its step ([#1278](https://github.com/inkatze/planwright/issues/1278)) ([db0409e](https://github.com/inkatze/planwright/commit/db0409e4061de3a183af608908a0ff2ea2f779cb))
* **secret-screen:** a gitleaks that cannot run is no longer reported as a secret ([#1307](https://github.com/inkatze/planwright/issues/1307)) ([803ec09](https://github.com/inkatze/planwright/commit/803ec091b268472fffcfb81231c354cd4a978a9f))


### Performance Improvements

* **core:** the hook launcher starts fewer processes, so the speed floor tightens to 20% ([#1306](https://github.com/inkatze/planwright/issues/1306)) ([ee82f35](https://github.com/inkatze/planwright/commit/ee82f352b4956607adf04ceb78f531e1d84f208b))
* scope the step-events audit to the run's own sessions ([#1288](https://github.com/inkatze/planwright/issues/1288)) ([caacbb3](https://github.com/inkatze/planwright/commit/caacbb37d729558ea78f15599c7ad56614b3efbf))


### Reverts

* git revert this commit to fail a set-aside whose entry another call moved first ([d54c833](https://github.com/inkatze/planwright/commit/d54c833e059be99c6428fb1d09bf639999967093))

## [0.94.0](https://github.com/inkatze/planwright/compare/v0.93.0...v0.94.0) (2026-12-18)


### Features

* **core:** check every question bound for the operator before it is shown ([#1283](https://github.com/inkatze/planwright/issues/1283)) ([78a9829](https://github.com/inkatze/planwright/commit/78a9829561c15f40faa766163dc90236f6c9146f))
* **spec-format:** an unsigned amendment draft can commit on its own amendment branch ([#1289](https://github.com/inkatze/planwright/issues/1289)) ([ab6921b](https://github.com/inkatze/planwright/commit/ab6921b9af00816cc24f8ca10e21c4b611c176ce))
* workers sync with their base and test the merge without a prompt ([#1287](https://github.com/inkatze/planwright/issues/1287)) ([3722466](https://github.com/inkatze/planwright/commit/37224669b9be11a04dbfb4b98ab2a434409c2562))


### Bug Fixes

* **guard:** stop the worker guard crashing on loops under macOS bash 3.2 ([#1290](https://github.com/inkatze/planwright/issues/1290)) ([ebce857](https://github.com/inkatze/planwright/commit/ebce857c014a18987eedfeb230de66498da23335))
* **worker-settings:** let workers write step records under .claude/steps ([#1286](https://github.com/inkatze/planwright/issues/1286)) ([5442a69](https://github.com/inkatze/planwright/commit/5442a6983e6ee8bb488e11a65f3941d4e64b998f))

## [0.93.0](https://github.com/inkatze/planwright/compare/v0.92.0...v0.93.0) (2026-12-16)


### Features

* **core:** finish delivering the core executable ([#1275](https://github.com/inkatze/planwright/issues/1275)) ([64ab1a5](https://github.com/inkatze/planwright/commit/64ab1a58a1a7ca31880c178e852fcecf82cbf341))
* **core:** one live switch every slice merges behind (core-rewrite task 1.5) ([#1265](https://github.com/inkatze/planwright/issues/1265)) ([2ce0d61](https://github.com/inkatze/planwright/commit/2ce0d619650f19f0dfc7e916e48dcb18d30e5a9a))
* **core:** the core logs what it would decide at every tool call, beside the shell guards ([#1276](https://github.com/inkatze/planwright/issues/1276)) ([bb0b93f](https://github.com/inkatze/planwright/commit/bb0b93f9d3faf48d183b7bd0b25416756f9bcfc0))
* **core:** typed verbs for outward acts and the resolved-ref push check ([#1277](https://github.com/inkatze/planwright/issues/1277)) ([33c5157](https://github.com/inkatze/planwright/commit/33c5157dc6d8c7c18fd67488d60d129bd08b0a6f))


### Bug Fixes

* a cancelled decision-log write can no longer cut another writer's line ([#1269](https://github.com/inkatze/planwright/issues/1269)) ([71cdd32](https://github.com/inkatze/planwright/commit/71cdd32d6e17ca45e3499889b715c7d05908a31e))
* **core:** pin Go 1.27.5 so the vulnerability scan passes (GO-2026-7038) ([#1274](https://github.com/inkatze/planwright/issues/1274)) ([3c8297c](https://github.com/inkatze/planwright/commit/3c8297c82ea80fd34d82d8823a1e470495ba0008))
* **core:** stop a tracked case variant of the machine-local file from picking the core mirror ([#1280](https://github.com/inkatze/planwright/issues/1280)) ([1f7ccc2](https://github.com/inkatze/planwright/commit/1f7ccc2bfdd37d7eb6ee65ba6db0e360bd7430e9))
* **inception:** a plain-folder save stopped by a silent screen says to check the install ([#1268](https://github.com/inkatze/planwright/issues/1268)) ([485d3f2](https://github.com/inkatze/planwright/commit/485d3f245a3a61e8d0bd8e6d813711be682bc065))
* **inception:** find a key inside an uncompressed archive when gitleaks is installed ([#1266](https://github.com/inkatze/planwright/issues/1266)) ([f5b78f7](https://github.com/inkatze/planwright/commit/f5b78f7d3199343be749f76f436ce7c3bc4dca53))
* **lock-lib:** keep a hold whose release lost a helper; add pool leak diagnostics ([#1282](https://github.com/inkatze/planwright/issues/1282)) ([1fcf122](https://github.com/inkatze/planwright/commit/1fcf1220d658eaaf31797a08808e48e2300356a0))
* **mission-control:** a runner upgrade restarts watcher loops still running the old install ([#1272](https://github.com/inkatze/planwright/issues/1272)) ([7576588](https://github.com/inkatze/planwright/commit/7576588a3df3eb7537f55fad02e974fb995439df))
* **tests:** expect launcher paths under the physical temp dir in the core launcher and shadow-hook tests ([#1281](https://github.com/inkatze/planwright/issues/1281)) ([6937b87](https://github.com/inkatze/planwright/commit/6937b8727b502011e962a4ecb62bb2087eda6394))
* **tests:** expect the core-delivery repair path under the physical temp dir ([#1279](https://github.com/inkatze/planwright/issues/1279)) ([fb35397](https://github.com/inkatze/planwright/commit/fb3539725f6cd45407a2aa3bdca72daf0d4d03fd))
* the credential Read denies cover the account file's copies and recased paths ([#1270](https://github.com/inkatze/planwright/issues/1270)) ([e7335ec](https://github.com/inkatze/planwright/commit/e7335ec2df282be023c95a8636fa7dc413ab3886))

## [0.92.0](https://github.com/inkatze/planwright/compare/v0.91.0...v0.92.0) (2026-12-09)


### Features

* **core:** Go quality gate and redaction hardening (split of [#1236](https://github.com/inkatze/planwright/issues/1236)) ([#1258](https://github.com/inkatze/planwright/issues/1258)) ([f7e9cbc](https://github.com/inkatze/planwright/commit/f7e9cbc75802cefd062c8fbc765b13c5b7739d0f))


### Bug Fixes

* a launched session derives the adopter overlay, step context and record heads itself ([#1032](https://github.com/inkatze/planwright/issues/1032)) ([9671b5f](https://github.com/inkatze/planwright/commit/9671b5f286b4878f390e3e4ac2a34574dfec513d))
* a worker's permission prompt reaches mission control in seconds ([#1260](https://github.com/inkatze/planwright/issues/1260)) ([6d93651](https://github.com/inkatze/planwright/commit/6d93651498f541dab70bdc62ebf07583257d5c07))
* fail the options check on a stale reference row and mark keys that ship unset ([#1259](https://github.com/inkatze/planwright/issues/1259)) ([173196f](https://github.com/inkatze/planwright/commit/173196f26044921414c4193ea495ab54991bd53d))
* **mc-usage:** release a quota hold with no five-hour window, stagger resumes ([#1254](https://github.com/inkatze/planwright/issues/1254)) ([de3c362](https://github.com/inkatze/planwright/commit/de3c362ea9f0c40d925ba4603810ceededd1b947))
* refuse paths the venture secret screen cannot vouch for instead of reporting clean ([#1264](https://github.com/inkatze/planwright/issues/1264)) ([89d637d](https://github.com/inkatze/planwright/commit/89d637d6b3cfaa8ee72eaf4a407ebb5bb6eae2a3))
* resolve the kickoff's location first and name its amendment branch ([#1026](https://github.com/inkatze/planwright/issues/1026)) ([fb10e1e](https://github.com/inkatze/planwright/commit/fb10e1e936cd509c9d7eb7834d44907637f3595b))
* workers run step scripts and their stack's test commands without a prompt ([#1256](https://github.com/inkatze/planwright/issues/1256)) ([fb4d623](https://github.com/inkatze/planwright/commit/fb4d6235d593d03bc267095804c28d9940a5e11f))


### Performance Improvements

* the secret screen starts gitleaks twice per file instead of five times ([#1263](https://github.com/inkatze/planwright/issues/1263)) ([6e27576](https://github.com/inkatze/planwright/commit/6e2757645c189ab08bc40d28583bfefd74ee7f41))

## [0.91.0](https://github.com/inkatze/planwright/compare/v0.90.0...v0.91.0) (2026-12-08)


### Features

* **fleet:** refuse bare mode on every launch and stop a worker running without planwright ([#1240](https://github.com/inkatze/planwright/issues/1240)) ([a970bdb](https://github.com/inkatze/planwright/commit/a970bdbaa3caef0300b3f71cfe424596a50c68b3))


### Bug Fixes

* refuse a step record that names a pipeline entry skill ([#1239](https://github.com/inkatze/planwright/issues/1239)) ([7d0d1d1](https://github.com/inkatze/planwright/commit/7d0d1d16764519f1a0b601397eaa905cc98e075a))

## [0.90.0](https://github.com/inkatze/planwright/compare/v0.89.0...v0.90.0) (2026-12-08)


### Features

* **core:** add the fake clock and the workflow-step rule ([#1244](https://github.com/inkatze/planwright/issues/1244)) ([d639f47](https://github.com/inkatze/planwright/commit/d639f4772f978953b45dbcba9c99bdfda017e163))
* **core:** compare a moved script with its shell original and time hook calls ([#1235](https://github.com/inkatze/planwright/issues/1235)) ([3796b9d](https://github.com/inkatze/planwright/commit/3796b9da5cd53ffb2de4578013870932fdcfcce1))
* **core:** hold the store's migration list to appending ([#1232](https://github.com/inkatze/planwright/issues/1232)) ([6600318](https://github.com/inkatze/planwright/commit/66003185d5bb16996f31eca20738093c5ac17562))
* **core:** language-neutral auditability rule and superseded-shell guards ([#1248](https://github.com/inkatze/planwright/issues/1248)) ([c3de581](https://github.com/inkatze/planwright/commit/c3de58134ae55f8222848b397d5e5ef9224f6b5f))
* **core:** narrow the permission floor to its four kinds of act (core-rewrite task 1.4) ([#1246](https://github.com/inkatze/planwright/issues/1246)) ([f30ad4d](https://github.com/inkatze/planwright/commit/f30ad4df677f7b703c38b8f3ce25f83b8d66b7fb))
* **doctrine:** keep each doc's rule block in a rule file beside it ([#1233](https://github.com/inkatze/planwright/issues/1233)) ([2d3a682](https://github.com/inkatze/planwright/commit/2d3a68262d20161efa599d11c10a6274d116c9e6))
* **release:** marketplace installs follow the release branch ([#1237](https://github.com/inkatze/planwright/issues/1237)) ([2aca97c](https://github.com/inkatze/planwright/commit/2aca97c35ccb45b103f382033b6a0d19719c068a))


### Bug Fixes

* **ci:** allowlist the permission-floor curl fixture's squash-merge fingerprint ([#1252](https://github.com/inkatze/planwright/issues/1252)) ([dfb87de](https://github.com/inkatze/planwright/commit/dfb87de2817a8901a335798a4cf5e4ce0439108c))
* **ci:** scan only a pull request's own commits for secrets ([#1241](https://github.com/inkatze/planwright/issues/1241)) ([82c454a](https://github.com/inkatze/planwright/commit/82c454a265c682a3f780e63f743815bb2c7e1d86))
* **ci:** skip PR-Agent on the ready flip when cubic already reviewed the head ([#1250](https://github.com/inkatze/planwright/issues/1250)) ([1f5877c](https://github.com/inkatze/planwright/commit/1f5877c3336595c83bc8f2c8835f4268ab9145d6))
* **core:** move the core launcher to libexec/ so newer Claude CLIs validate the plugin ([#1253](https://github.com/inkatze/planwright/issues/1253)) ([f86f103](https://github.com/inkatze/planwright/commit/f86f103e97c689453977fc9516bb86d29f2057ad))
* **core:** refuse name@host text unless a version follows the @ ([#1231](https://github.com/inkatze/planwright/issues/1231)) ([0162f3c](https://github.com/inkatze/planwright/commit/0162f3c718892f86766a1091fe13b218dbe3f794))
* end the orphan scan's command-line read when a read fails instead of spinning ([#1229](https://github.com/inkatze/planwright/issues/1229)) ([f7b24d6](https://github.com/inkatze/planwright/commit/f7b24d6e89c8f8e8cacf9df694fe6e5593692af1))
* judge a check list past 100 entries instead of refusing it ([#1249](https://github.com/inkatze/planwright/issues/1249)) ([34aed80](https://github.com/inkatze/planwright/commit/34aed806a5cfc598323be8b3592f300b521ef59c))
* keep the root chain silent for a writer-mode root holding only the installed core ([#1227](https://github.com/inkatze/planwright/issues/1227)) ([51d9466](https://github.com/inkatze/planwright/commit/51d9466dc87ad7e01fb718c2d989dcff0f07aa98))
* let a spec-only amendment draft converge and publish ([#1245](https://github.com/inkatze/planwright/issues/1245)) ([1f080ab](https://github.com/inkatze/planwright/commit/1f080ab68459944488bd1c03fc45d595d08f3624))
* let the ready-flip gh stub parse under macOS's bash 3.2 ([#1251](https://github.com/inkatze/planwright/issues/1251)) ([ae9be75](https://github.com/inkatze/planwright/commit/ae9be75a776ab4fd2dc2dea3e11f2f10cadc5cb8))
* queued launches start again after a mission-control handover ([#1247](https://github.com/inkatze/planwright/issues/1247)) ([c0a9fd1](https://github.com/inkatze/planwright/commit/c0a9fd1ab7c57d20a577f7550f2e61c1381e8ef8))

## [0.89.0](https://github.com/inkatze/planwright/compare/v0.88.0...v0.89.0) (2026-12-05)


### Features

* **core:** deliver the core executable through a pinned, attested release and a verifying launcher ([#1221](https://github.com/inkatze/planwright/issues/1221)) ([3fc177a](https://github.com/inkatze/planwright/commit/3fc177af7ae477f3d27289364b2ee83f7fb2a699))
* **core:** the must-allow set and the check every go-live runs ([#1228](https://github.com/inkatze/planwright/issues/1228)) ([5d9867a](https://github.com/inkatze/planwright/commit/5d9867ac06f32def76fabfc37a36ba99882b7dc0))
* **polish:** stop a run whose own fixes keep causing regressions ([#1225](https://github.com/inkatze/planwright/issues/1225)) ([98ec660](https://github.com/inkatze/planwright/commit/98ec6605ade66c6539ba49ea5a2ff574e2ab4579))


### Bug Fixes

* **plugin:** add a plugin icon so the strict manifest validator passes ([#1226](https://github.com/inkatze/planwright/issues/1226)) ([8c7969e](https://github.com/inkatze/planwright/commit/8c7969e883899ecc4a21975b4bd54ec50afec18b))
* **release:** sign the core pin commit so the release PR is not blocked ([#1223](https://github.com/inkatze/planwright/issues/1223)) ([e4e00b7](https://github.com/inkatze/planwright/commit/e4e00b762df3a9f25dcef333f569bc2b62e22b25))
* **worker-settings:** workers cannot read the local-only backups folder ([#1218](https://github.com/inkatze/planwright/issues/1218)) ([d510e5a](https://github.com/inkatze/planwright/commit/d510e5a6314dd0ff6d3e39c8976ed39d2becebb5))

## [0.88.0](https://github.com/inkatze/planwright/compare/v0.87.0...v0.88.0) (2026-12-03)


### Features

* **core:** add the core executable with its decision engine, floor and offline replay ([#1206](https://github.com/inkatze/planwright/issues/1206)) ([26d0c9d](https://github.com/inkatze/planwright/commit/26d0c9dcadf3e465e7720cf15a574f23db25ee93))
* start the PR-Agent review from a bot-review label ([#1195](https://github.com/inkatze/planwright/issues/1195)) ([4cb496c](https://github.com/inkatze/planwright/commit/4cb496caab7c1a888340a71084bc7055d0cf5cf0))


### Bug Fixes

* ignore the core redaction test-fixture keys in the secret scan ([#1209](https://github.com/inkatze/planwright/issues/1209)) ([c06349a](https://github.com/inkatze/planwright/commit/c06349a3dab6be03fd60890b353005eb32c48d4f))

## [0.87.0](https://github.com/inkatze/planwright/compare/v0.86.0...v0.87.0) (2026-12-02)


### Features

* **doctrine:** mechanical-enforcement rule and its enforcement lens ([#1204](https://github.com/inkatze/planwright/issues/1204)) ([09d1a71](https://github.com/inkatze/planwright/commit/09d1a7122cb1a261f289bd8e1d1aa48cc457f7ac))


### Bug Fixes

* **fleet-streamjson:** refuse an answer file with no allow or deny ([#1199](https://github.com/inkatze/planwright/issues/1199)) ([2e21c3a](https://github.com/inkatze/planwright/commit/2e21c3a52f1c62383b830e25749f886f1ac2292f))

## [0.86.0](https://github.com/inkatze/planwright/compare/v0.85.0...v0.86.0) (2026-12-01)


### Features

* **spec:** core-rewrite kickoff sign-off ([#1194](https://github.com/inkatze/planwright/issues/1194)) ([91547fa](https://github.com/inkatze/planwright/commit/91547fa2fc8cef1db5b059a087b333b2d2eb1168))
* **spec:** guard-coverage test-time warning band kickoff sign-off ([#1012](https://github.com/inkatze/planwright/issues/1012)) ([8c4f8fe](https://github.com/inkatze/planwright/commit/8c4f8fef919527c197f1468aea92fb4cd5abc524))


### Bug Fixes

* **ci:** keep a later push from cancelling the release commit's CI ([#1192](https://github.com/inkatze/planwright/issues/1192)) ([fa3f0ed](https://github.com/inkatze/planwright/commit/fa3f0eddcddb4deaccda8bb04b2a0545d3a40a65))
* **gates:** count a skipped PR-Agent check only with its opt-out ([#1197](https://github.com/inkatze/planwright/issues/1197)) ([6849bfd](https://github.com/inkatze/planwright/commit/6849bfde83b18a171910aa7bf81f30b1623e7cd7))
* **worker-guard:** approve workers' routine test, dependency and step-record runs as they spell them ([#1198](https://github.com/inkatze/planwright/issues/1198)) ([654df31](https://github.com/inkatze/planwright/commit/654df31174c64b2ce235e37241cfa9e3fc67d305))

## [0.85.0](https://github.com/inkatze/planwright/compare/v0.84.0...v0.85.0) (2026-11-30)


### Features

* **ci:** run the Alpine install smoke once in its own job ([#1051](https://github.com/inkatze/planwright/issues/1051)) ([fc7c858](https://github.com/inkatze/planwright/commit/fc7c858f3f1307c70fafb62d5f9925af8393a04b))
* hold compute runs off a registry-held host, and off a shared one while its owner is active ([#998](https://github.com/inkatze/planwright/issues/998)) ([e94b729](https://github.com/inkatze/planwright/commit/e94b7298cf7022b7b21d0ddbb575f0a57a9ad77d))
* narrow the hooks-directory file-tool deny to the real hooks path ([#1056](https://github.com/inkatze/planwright/issues/1056)) ([74617d9](https://github.com/inkatze/planwright/commit/74617d958a030f030eeb00bb0989ab77b512986d))
* **tower-session:** record the kind of command that marked a session ([#1010](https://github.com/inkatze/planwright/issues/1010)) ([59ee104](https://github.com/inkatze/planwright/commit/59ee104eea7be2bdbbd6ec43e53a7e00cae79a5e))
* **tower:** check placement, isolation and plugin enforcement at tower and orchestrator bring-up ([#1048](https://github.com/inkatze/planwright/issues/1048)) ([2a8ea29](https://github.com/inkatze/planwright/commit/2a8ea29a5b9a79337ebf91ac82c4dfef136f6f12))


### Bug Fixes

* **guard:** let a stacked PR's worker merge its own base branch ([#949](https://github.com/inkatze/planwright/issues/949)) ([3fa9e7c](https://github.com/inkatze/planwright/commit/3fa9e7c179c9cdd73b15a3adf88b042005916bbd))
* let a worker launched on a spec's sign-off PR land a forward-merge of main ([#1140](https://github.com/inkatze/planwright/issues/1140)) ([6bf0f88](https://github.com/inkatze/planwright/commit/6bf0f887fbb73a371a3cdaf08452a91ba3cbe655))
* let usage rungs at 100 repeat so a ladder-off override cannot pin a quota hold ([#1186](https://github.com/inkatze/planwright/issues/1186)) ([7a983cd](https://github.com/inkatze/planwright/commit/7a983cd2baf191a12bb3a4cac9d1e495777d324e))
* make the posture check's jq failures diagnosable and retried ([#1183](https://github.com/inkatze/planwright/issues/1183)) ([83e2254](https://github.com/inkatze/planwright/commit/83e2254a755aef6c02ae4afd34a2b85b5e4fad5a))
* **policy-guard:** close push and API paths that could reach main unseen ([#1193](https://github.com/inkatze/planwright/issues/1193)) ([17b9c60](https://github.com/inkatze/planwright/commit/17b9c60e0d640acee19c88ca8c26091db2b35091))
* read every page of a pull request's changed files in readiness ([#1187](https://github.com/inkatze/planwright/issues/1187)) ([3ab6e20](https://github.com/inkatze/planwright/commit/3ab6e2094f542f732053fc02b84331666a3af678))
* record the PR base for sessions on spec PR branches so their step scripts run ([#1189](https://github.com/inkatze/planwright/issues/1189)) ([949f3cd](https://github.com/inkatze/planwright/commit/949f3cdf1ee149843a8287bce4e1fac31fb4bcc8))
* refuse agent pushes to spec PR branches but a recorded worker's clean merge of main ([#1155](https://github.com/inkatze/planwright/issues/1155)) ([1179a81](https://github.com/inkatze/planwright/commit/1179a811dc6f00bf9906094f7fb7c392885da703))
* refuse mission control's Bash writes into a repository ([#1190](https://github.com/inkatze/planwright/issues/1190)) ([5c84f53](https://github.com/inkatze/planwright/commit/5c84f53e5422dfda60642731561f0458a5d333d2))
* run PR-Agent on drafts and flip only after its review ([#1188](https://github.com/inkatze/planwright/issues/1188)) ([92dee5c](https://github.com/inkatze/planwright/commit/92dee5c1d5b999de5092645b4a0400d5bbdbf565))

## [0.84.0](https://github.com/inkatze/planwright/compare/v0.83.0...v0.84.0) (2026-11-25)


### Features

* auto-approve routine worker commands in the worker guard ([#1180](https://github.com/inkatze/planwright/issues/1180)) ([57656cf](https://github.com/inkatze/planwright/commit/57656cf5bffb1f67fa6fe926facd6a1485a3e14c))


### Bug Fixes

* count same-second launches in the host-wide session bound ([#1177](https://github.com/inkatze/planwright/issues/1177)) ([f05ee75](https://github.com/inkatze/planwright/commit/f05ee75a15431c12fb3164f17fd323c37e15e4cf))
* stop a worker running a script it committed without a prompt ([#1179](https://github.com/inkatze/planwright/issues/1179)) ([ac222f9](https://github.com/inkatze/planwright/commit/ac222f9f19e04e6c0b2d47561c9f4326d8d65d67))

## [0.83.0](https://github.com/inkatze/planwright/compare/v0.82.1...v0.83.0) (2026-11-24)


### Features

* add the run-record measurement kit ([#1049](https://github.com/inkatze/planwright/issues/1049)) ([7b34a2c](https://github.com/inkatze/planwright/commit/7b34a2cd61ba0db714440c55638323e83750aa97))


### Bug Fixes

* a declared check command or command step never approves a step-script call ([#1176](https://github.com/inkatze/planwright/issues/1176)) ([2c6810a](https://github.com/inkatze/planwright/commit/2c6810a13188a20e87922fbd3e1de9c5103006f5))
* correct the recover exit code in the fleet-streamjson usage comment ([#1173](https://github.com/inkatze/planwright/issues/1173)) ([c47da7b](https://github.com/inkatze/planwright/commit/c47da7bcf6f7a68f85df9600ab895a1953213973))

## [0.82.1](https://github.com/inkatze/planwright/compare/v0.82.0...v0.82.1) (2026-11-24)


### Bug Fixes

* a declared check command that writes or runs code never partners a worker's own push ([#1172](https://github.com/inkatze/planwright/issues/1172)) ([ea8913b](https://github.com/inkatze/planwright/commit/ea8913b93faa1b6f65516f9ee79bd2cb1943d82b))
* hold a declared markdownlint or mise run to the screen the undeclared one passes ([#1160](https://github.com/inkatze/planwright/issues/1160)) ([4f5c6e8](https://github.com/inkatze/planwright/commit/4f5c6e807a77061fcdee072e5b81870ff4c67431))
* readiness gates a rename by its old path as well as its new one ([#1170](https://github.com/inkatze/planwright/issues/1170)) ([4c17fc2](https://github.com/inkatze/planwright/commit/4c17fc2a0b64761277073152133b673a04237049))
* step-record write refuses a head that names no commit ([#1169](https://github.com/inkatze/planwright/issues/1169)) ([a493add](https://github.com/inkatze/planwright/commit/a493addf6af81b6b6450aa9dc56b71bc225c405a))

## [0.82.0](https://github.com/inkatze/planwright/compare/v0.81.0...v0.82.0) (2026-11-23)


### Features

* add a --lefthook-edit launch opt-in for a worker's own worktree ([#1137](https://github.com/inkatze/planwright/issues/1137)) ([b8ff36b](https://github.com/inkatze/planwright/commit/b8ff36b8076550c70da067e24d2bdc0af75e1ef9))
* **control-plane:** record the measurement baseline and its method ([#1159](https://github.com/inkatze/planwright/issues/1159)) ([456818c](https://github.com/inkatze/planwright/commit/456818ccf8b3a63a74d50a35913ebe7c9d8d48ae))
* **human-gates:** add the class test and the automatic merge rows to the doctrine ([#1050](https://github.com/inkatze/planwright/issues/1050)) ([2b43a92](https://github.com/inkatze/planwright/commit/2b43a9270f9308719ac0278affecf38c20a20308))
* let /orchestrate fast-forward a clean, lagging primary checkout (opt-in) ([#1147](https://github.com/inkatze/planwright/issues/1147)) ([839486e](https://github.com/inkatze/planwright/commit/839486e9a6075aef794c09fad196c057abbd401d))
* let a launched worker publish a leased rewrite of its own draft branch ([#1158](https://github.com/inkatze/planwright/issues/1158)) ([c0abac7](https://github.com/inkatze/planwright/commit/c0abac77669634fa38d9f703b9dee607cc54bb96))
* let a worker's own push, PR edit or export follow a commit or a gate task ([#1145](https://github.com/inkatze/planwright/issues/1145)) ([eef8c33](https://github.com/inkatze/planwright/commit/eef8c33f74d7bddb80592b97ff18781f56635c9b))
* **worker-guard:** approve a repository's declared check commands ([#1148](https://github.com/inkatze/planwright/issues/1148)) ([a0ee8d8](https://github.com/inkatze/planwright/commit/a0ee8d8ae765622ed7fc83fe4febd01fd18838ab))


### Bug Fixes

* an unreadable fleet registry fails the read instead of reading as empty ([#1161](https://github.com/inkatze/planwright/issues/1161)) ([57bcafe](https://github.com/inkatze/planwright/commit/57bcafe56c4c4e33405a563900cce00c6683353e))
* close four ways a worker could write or run what the guard should stop ([#1143](https://github.com/inkatze/planwright/issues/1143)) ([47fa6de](https://github.com/inkatze/planwright/commit/47fa6de7cd27dbe27d8eec15b016f766813da3c4))
* defer git help requests and close fish -c bypasses in the command guards ([#1146](https://github.com/inkatze/planwright/issues/1146)) ([4c1665a](https://github.com/inkatze/planwright/commit/4c1665ab629ca09294523a02f4051bf07ce385cb))
* hub hears every unanswerable worker prompt; workers' own push, PR edit and export pre-approved ([#1126](https://github.com/inkatze/planwright/issues/1126)) ([9614742](https://github.com/inkatze/planwright/commit/96147421c14b2fa2f95f3bf0845206908978babc))
* keep a program's mission-control wakes out of worker sessions ([#1151](https://github.com/inkatze/planwright/issues/1151)) ([8e8e64e](https://github.com/inkatze/planwright/commit/8e8e64ef92541c708d10afa9a598ea988ba38ec4))
* **launch:** exempt kinds that run no local work from the host-wide bound ([#965](https://github.com/inkatze/planwright/issues/965)) ([9688bbf](https://github.com/inkatze/planwright/commit/9688bbfaebc93624745825d3aeff230edcacd12d))
* merge-ready raises nothing for a merged, closed or bot-unreviewed pull request ([#1004](https://github.com/inkatze/planwright/issues/1004)) ([d235d7b](https://github.com/inkatze/planwright/commit/d235d7bf1dddce583c4f10ab35e46c0d9b023195))
* prompt on hand-timed step records and keep step scripts on the worker's own worktree ([#1166](https://github.com/inkatze/planwright/issues/1166)) ([9e75d1a](https://github.com/inkatze/planwright/commit/9e75d1a99051c821a3892e6b14b018a09fff9581))
* raise an alarm when a worker parks waiting on the operator ([#1150](https://github.com/inkatze/planwright/issues/1150)) ([2fdc8b4](https://github.com/inkatze/planwright/commit/2fdc8b4936b7ac37594cf54ba1e0ebe132734428))
* raise prompts of a live stream-json worker the launcher has no row for ([#1136](https://github.com/inkatze/planwright/issues/1136)) ([1ae44c5](https://github.com/inkatze/planwright/commit/1ae44c52943d9edb9a1add5aa826a661d93c6721))
* readiness accepts a finished spec bundle that predates kickoff and has no kickoff brief ([#1142](https://github.com/inkatze/planwright/issues/1142)) ([db598a0](https://github.com/inkatze/planwright/commit/db598a0e9409ad3106e14ec1ac51409ec8f07d03))
* readiness accepts a PR-Agent re-run and an archived observation ([#1163](https://github.com/inkatze/planwright/issues/1163)) ([8f9b430](https://github.com/inkatze/planwright/commit/8f9b430ca6a8c9c6b983c19986f5c9cfbefebb8f))
* readiness offers the flip when a draft's only post-pr completion is another unit's ([#1157](https://github.com/inkatze/planwright/issues/1157)) ([4b2d740](https://github.com/inkatze/planwright/commit/4b2d7403ab69bd9e01b4d9ac9dcf41f87816c95e))
* register an orchestrator's dispatched workers under its program ([#1162](https://github.com/inkatze/planwright/issues/1162)) ([5633e1e](https://github.com/inkatze/planwright/commit/5633e1e4e92ed315fe8eafda94d2d386539042c9))
* report a steer the worker never read instead of losing it silently ([#1165](https://github.com/inkatze/planwright/issues/1165)) ([514f12b](https://github.com/inkatze/planwright/commit/514f12b465c24615c79d1bec526aab41825ac19a))
* stop relaying events whose subject is gone, and prune them on request ([#1034](https://github.com/inkatze/planwright/issues/1034)) ([6243350](https://github.com/inkatze/planwright/commit/6243350b400b50f369f766c93d9d4fb1f30493b0))
* stop the command guards auto-allowing abbreviated or hidden git config writes ([#1139](https://github.com/inkatze/planwright/issues/1139)) ([429e464](https://github.com/inkatze/planwright/commit/429e46470647fd17862d3c316ae5317e0c5eb415))
* stop the freshness gate refusing a sign-off entry whose prose opens with Class: ([#1141](https://github.com/inkatze/planwright/issues/1141)) ([ef33930](https://github.com/inkatze/planwright/commit/ef339309a71316c5954349f80a11b7d890e8230a))

## [0.81.0](https://github.com/inkatze/planwright/compare/v0.80.0...v0.81.0) (2026-11-20)


### Features

* let workers reset and fast-forward their own branch's worktree through one guarded helper ([#1119](https://github.com/inkatze/planwright/issues/1119)) ([8943054](https://github.com/inkatze/planwright/commit/89430540362e48c1b6bd4079376d54606c03d6a2))


### Bug Fixes

* attribute a step run to the worktree it is recorded in, not the session's launch directory ([#1110](https://github.com/inkatze/planwright/issues/1110)) ([d50f8e1](https://github.com/inkatze/planwright/commit/d50f8e1b0e6612cb885a1c821e1473aff8df60f0))
* let a spec PR's own session merge main and fast-forward to its PR head ([#1118](https://github.com/inkatze/planwright/issues/1118)) ([35c827e](https://github.com/inkatze/planwright/commit/35c827e88f81ae1ba0f2a454289ab29cbb2487ef))
* name each way readiness cannot read a bundle's status, and read it the same from any directory ([#1115](https://github.com/inkatze/planwright/issues/1115)) ([64720e4](https://github.com/inkatze/planwright/commit/64720e44c51e20064b4cdaa9ce37dd9eb8cb435a))
* predict conflicts only between branches with an open pull request ([#1120](https://github.com/inkatze/planwright/issues/1120)) ([bba0c4c](https://github.com/inkatze/planwright/commit/bba0c4c544c6164685321dbbf4fb7b96053ef78d))
* read the fixture process table past a malformed ps line ([#1125](https://github.com/inkatze/planwright/issues/1125)) ([67aab29](https://github.com/inkatze/planwright/commit/67aab2952081e5af8c8af21555102daa012353a4))
* refuse a review request that GitHub accepts but never adds ([#1130](https://github.com/inkatze/planwright/issues/1130)) ([48134db](https://github.com/inkatze/planwright/commit/48134dbea114567743f76d37be163d8357707aed))
* stop approving a command that trusts an assignment a later & backgrounds ([#1123](https://github.com/inkatze/planwright/issues/1123)) ([b4b2da4](https://github.com/inkatze/planwright/commit/b4b2da4fe660894b42bd3913466b666f848b59d2))
* stop git reads of a worker's checkout from running what the worker planted ([#1112](https://github.com/inkatze/planwright/issues/1112)) ([d9a1b77](https://github.com/inkatze/planwright/commit/d9a1b772e5b08cc00b1461f8ba488622051de1f5))
* **tests:** give every test file a deadline on macOS, where timeout(1) is missing ([#1122](https://github.com/inkatze/planwright/issues/1122)) ([c96bbcc](https://github.com/inkatze/planwright/commit/c96bbccceeb399eafff1973406de5111ff16683f))
* wait for a stopped worker to actually stop before the close re-reads the tree (flaky c25) ([#1113](https://github.com/inkatze/planwright/issues/1113)) ([6b9bd00](https://github.com/inkatze/planwright/commit/6b9bd004df4fb93bdee54b0cf6926efdb085a378))
* wait for the last launch to leave the worktree before a reuse launch in tests ([#1128](https://github.com/inkatze/planwright/issues/1128)) ([cf9f873](https://github.com/inkatze/planwright/commit/cf9f87337840715df57998ac54e60e1ccfe7b816))

## [0.80.0](https://github.com/inkatze/planwright/compare/v0.79.0...v0.80.0) (2026-11-19)


### Features

* a PR-Agent pass retires a limited cubic-pr on the same head ([#1009](https://github.com/inkatze/planwright/issues/1009)) ([eaef767](https://github.com/inkatze/planwright/commit/eaef7671a0ab4bc017f384df5a9a279c4f3e71ed))
* approve more routine worker commands without a prompt ([#1105](https://github.com/inkatze/planwright/issues/1105)) ([175d55f](https://github.com/inkatze/planwright/commit/175d55fb4eb37795e66cd2bffe93953a0730c1f3))
* let a misdated step record be corrected by an append-only supersede ([#1098](https://github.com/inkatze/planwright/issues/1098)) ([1971ed8](https://github.com/inkatze/planwright/commit/1971ed8ea6727adb61b719958c3422d0eb650d80))


### Bug Fixes

* cut the process starts in mission control's panel digest ([#1107](https://github.com/inkatze/planwright/issues/1107)) ([c5d080a](https://github.com/inkatze/planwright/commit/c5d080a0bf7d8715af0b5f9efcb4e811aa27e938))
* let readiness flip a draft whose only gap is the bot review its flip fires ([#1108](https://github.com/inkatze/planwright/issues/1108)) ([0c8b7bd](https://github.com/inkatze/planwright/commit/0c8b7bd6468572809fbaf6718383e14376615857))
* **lock-lib:** finish a release a second signal interrupted, so the pool test leaves no stray lock ([#1106](https://github.com/inkatze/planwright/issues/1106)) ([d998a14](https://github.com/inkatze/planwright/commit/d998a148a109da83d7d19c5536939308ae4666c1))
* **policy-guard:** stop mission-control writes reaching settings through links and redirects ([#1091](https://github.com/inkatze/planwright/issues/1091)) ([eb0c3fe](https://github.com/inkatze/planwright/commit/eb0c3fe36163a61c8fed842890dcc20fe113137e))
* refuse git commands that run a filter program on the kickoff push script ([#1092](https://github.com/inkatze/planwright/issues/1092)) ([f0ffd7d](https://github.com/inkatze/planwright/commit/f0ffd7d0ad94bf95fb11fbc37052173a7d0998c5))
* refuse tail -f /dev/null and sleep infinity holders, and report adopted ones ([#1111](https://github.com/inkatze/planwright/issues/1111)) ([c487d72](https://github.com/inkatze/planwright/commit/c487d7282ebbab5b874650a891a6e4330d30f60e))
* run PR-Agent once per pull request, on the run the ready flip fires ([#1104](https://github.com/inkatze/planwright/issues/1104)) ([d6eddf3](https://github.com/inkatze/planwright/commit/d6eddf3a431de80af0ab9e4434ec7d33d8a6b9ab))
* stop test suites leaking stream-json sessions, and report orphaned ones ([#1095](https://github.com/inkatze/planwright/issues/1095)) ([e75fd2f](https://github.com/inkatze/planwright/commit/e75fd2f24372be57f21883054e105e5e03191e66))
* stop workers editing user-level and system git config through the file tools ([#1099](https://github.com/inkatze/planwright/issues/1099)) ([510d234](https://github.com/inkatze/planwright/commit/510d234e49dc9f80cc833d38c2056c6051a3cc43))

## [0.79.0](https://github.com/inkatze/planwright/compare/v0.78.0...v0.79.0) (2026-11-18)


### Features

* refuse a step record that overstates what happened (step-record truth check) ([#1037](https://github.com/inkatze/planwright/issues/1037)) ([0726af6](https://github.com/inkatze/planwright/commit/0726af6316c07f090e11c8d7a1e796c3ca407f69))
* **spec:** control-plane kickoff sign-off ([#1087](https://github.com/inkatze/planwright/issues/1087)) ([d535036](https://github.com/inkatze/planwright/commit/d535036b774a1058d9066129721a0dbffcd35a29))


### Bug Fixes

* a deny answer always carries a non-empty message ([#1022](https://github.com/inkatze/planwright/issues/1022)) ([d05f743](https://github.com/inkatze/planwright/commit/d05f7432f7b8a3e3cc7725046abd923f33f367a3))
* **ci:** give PR-Agent a full review on a push that brings in a merge ([#1085](https://github.com/inkatze/planwright/issues/1085)) ([5e867a3](https://github.com/inkatze/planwright/commit/5e867a3769cd06c285af37b588a32d8dd19a54f9))
* close two kickoff-push detection gaps in the policy guard ([#991](https://github.com/inkatze/planwright/issues/991)) ([40347ed](https://github.com/inkatze/planwright/commit/40347ed631b8f90bfb710ee940a8628b36e1ef9f))
* let mission control write and read its own program-home stores ([#1024](https://github.com/inkatze/planwright/issues/1024)) ([d16165a](https://github.com/inkatze/planwright/commit/d16165a8f345832de887a46bb7769cd6551cd1ad))
* **steps:** refuse a step record that does not match its branch ([#1052](https://github.com/inkatze/planwright/issues/1052)) ([35346cb](https://github.com/inkatze/planwright/commit/35346cb65d2d0c3690957a37a98a6da6f2b3dcfb))
* stop the command guards auto-allowing near-spellings of git exec options ([#1093](https://github.com/inkatze/planwright/issues/1093)) ([58a7782](https://github.com/inkatze/planwright/commit/58a7782fe00f3bfc149ebe3d55674a272c15e16d))
* stop the tower guard approving gh reads that print the token or environment or open a browser ([#1090](https://github.com/inkatze/planwright/issues/1090)) ([bde8f32](https://github.com/inkatze/planwright/commit/bde8f32e3fa60f0fae5f8b44253a130073ec966b))
* stop the worker guard approving gh reads that print the environment or open a browser ([#1089](https://github.com/inkatze/planwright/issues/1089)) ([de51428](https://github.com/inkatze/planwright/commit/de514288757d9c97ddd268d4169bb34187ab2cb7))

## [0.78.0](https://github.com/inkatze/planwright/compare/v0.77.0...v0.78.0) (2026-11-16)


### Features

* **mission-control:** refuse spec drift at readiness ([#1042](https://github.com/inkatze/planwright/issues/1042)) ([0a0344b](https://github.com/inkatze/planwright/commit/0a0344b8766a3f1affe93b9145d7892879ffea2c))


### Bug Fixes

* a waiting prompt request is always named in a new event ([#1003](https://github.com/inkatze/planwright/issues/1003)) ([03e1c37](https://github.com/inkatze/planwright/commit/03e1c3716a8faa0fb83e5f766c554302f29c597c))
* **fleet:** stop a worker's close from leaking processes forked while it runs ([#1077](https://github.com/inkatze/planwright/issues/1077)) ([acf159a](https://github.com/inkatze/planwright/commit/acf159a660d92703c3ed81b9caea586a6675c177))
* flight slot counting and brief retirement skip the primary checkout ([#1053](https://github.com/inkatze/planwright/issues/1053)) ([5f01949](https://github.com/inkatze/planwright/commit/5f01949e49ea2171c32477c6b7d97c1038a33baa))
* **guard:** close two sed -i false allows, one an outside-worktree write ([#1080](https://github.com/inkatze/planwright/issues/1080)) ([01abec2](https://github.com/inkatze/planwright/commit/01abec288493972d9c8448da05b6fc0f1fa58b45))
* **guard:** read a space-separated sed --expression value as the script ([#1076](https://github.com/inkatze/planwright/issues/1076)) ([50b7a4f](https://github.com/inkatze/planwright/commit/50b7a4f68a09e67fb3bab20ec8288e19608ce61d))
* **mission-control:** a handover stops replaying the old event backlog ([#1083](https://github.com/inkatze/planwright/issues/1083)) ([90261a0](https://github.com/inkatze/planwright/commit/90261a08916480b346bce09db99269056b9d85af))
* **mission-control:** a successor keeps its config overlays and starts in the program repo ([#1082](https://github.com/inkatze/planwright/issues/1082)) ([2ef8506](https://github.com/inkatze/planwright/commit/2ef85067dfba3b352ac4206432cba7494388f897))
* never retire a parked session, and report it as parked ([#1055](https://github.com/inkatze/planwright/issues/1055)) ([6459d14](https://github.com/inkatze/planwright/commit/6459d1492ab30f8370f148a757dfe68ff36f846c))
* read a Task &lt;id&gt; Dependencies item as its id in the state engine ([#1047](https://github.com/inkatze/planwright/issues/1047)) ([d3c0e02](https://github.com/inkatze/planwright/commit/d3c0e02ee62e8fde4b0b96b7ae9b0bd28a4a4e47))
* report a crashed tmux server as one event instead of a death per window ([#1078](https://github.com/inkatze/planwright/issues/1078)) ([7839619](https://github.com/inkatze/planwright/commit/7839619edbf9b78d971482d3e7d6c191fe981cf1))
* **self-review:** give lens sub-agents the command shape so polish stops waiting on prompts ([#1084](https://github.com/inkatze/planwright/issues/1084)) ([ba6e037](https://github.com/inkatze/planwright/commit/ba6e0370a27ae6e324f332c8264da2814336f3b0))
* **steps:** audit step records against the session's own events ([#963](https://github.com/inkatze/planwright/issues/963)) ([d6e9415](https://github.com/inkatze/planwright/commit/d6e94150c8f3b7de0fd2ccccc148d7050af3c820))
* **tests:** run-tests.sh workers die with it when the job is cancelled ([#1023](https://github.com/inkatze/planwright/issues/1023)) ([08d0ba5](https://github.com/inkatze/planwright/commit/08d0ba59962edc8b60b48665d14748246ed5b2c8))

## [0.77.0](https://github.com/inkatze/planwright/compare/v0.76.1...v0.77.0) (2026-11-16)


### Features

* **mission-control:** state the cadence result at consequential moments ([#1073](https://github.com/inkatze/planwright/issues/1073)) ([a4787ce](https://github.com/inkatze/planwright/commit/a4787ce29562f170c53ecb0cfabd469f8e668ed4))
* report a ready PR whose head still has an unfinished check ([#1029](https://github.com/inkatze/planwright/issues/1029)) ([0d9fd5d](https://github.com/inkatze/planwright/commit/0d9fd5d8bc99e7d461b0dcbb78e9152d8bc426b3))


### Bug Fixes

* **fleet:** show a pending prompt's owner and refuse a non-owner answer without --takeover ([#967](https://github.com/inkatze/planwright/issues/967)) ([d6dc575](https://github.com/inkatze/planwright/commit/d6dc5756563ce6cb30920bb40f498ed5ce1e334d))
* **guard:** never auto-approve worker reads of secrets ([#954](https://github.com/inkatze/planwright/issues/954)) ([c7b2636](https://github.com/inkatze/planwright/commit/c7b2636295da5d90634a47434aff79c8cdc49c33))
* pin CI's Claude Code CLI to the version contributors run ([#1000](https://github.com/inkatze/planwright/issues/1000)) ([6d45890](https://github.com/inkatze/planwright/commit/6d45890632052afbc9f0c4da2118e0328aa529dc))
* recover keeps a launcher worker's row; row-less workers route by their dispatch owner ([#978](https://github.com/inkatze/planwright/issues/978)) ([7591149](https://github.com/inkatze/planwright/commit/75911492fec6fc2eeca8725ded89e183f0b8a4f0))
* **tests:** stop test-poll-until's p7 kill from deleting the suite's scratch dir ([#1075](https://github.com/inkatze/planwright/issues/1075)) ([d7a3492](https://github.com/inkatze/planwright/commit/d7a34929afa3136a810987846aa022b29033f9f7))
* **tests:** wait for c15's detached supervisor while it lives, not a fixed 60s ([#1064](https://github.com/inkatze/planwright/issues/1064)) ([213a9ec](https://github.com/inkatze/planwright/commit/213a9ecef6f2e753b0eee691b59a1645ee6569d2))

## [0.76.1](https://github.com/inkatze/planwright/compare/v0.76.0...v0.76.1) (2026-11-15)


### Bug Fixes

* a reissued process id no longer makes a dead worker look alive ([#1005](https://github.com/inkatze/planwright/issues/1005)) ([60cfce4](https://github.com/inkatze/planwright/commit/60cfce4320cd2dee312f6e225e6b53c219320014))
* **ci:** retry a PR-Agent review the model left empty or unparseable ([#1067](https://github.com/inkatze/planwright/issues/1067)) ([bcf3ca3](https://github.com/inkatze/planwright/commit/bcf3ca30aa73a15580cbd66dc00a4713beeee432))
* compare spec stable IDs against the merge base ([#1001](https://github.com/inkatze/planwright/issues/1001)) ([d42cee4](https://github.com/inkatze/planwright/commit/d42cee44400c13bc89a89252aa2a3b8de622a4e7))
* **guard:** approve a worker's read line that starts with cd into its own worktree ([#1069](https://github.com/inkatze/planwright/issues/1069)) ([bfee4af](https://github.com/inkatze/planwright/commit/bfee4af2996b4a5cf2d81f75f30c1b4288346913))
* measure the oracle TERM-compliant timeout by poll count, not wall clock ([#1019](https://github.com/inkatze/planwright/issues/1019)) ([6f1ef28](https://github.com/inkatze/planwright/commit/6f1ef28d6c7a98480c0d8b3bc373a9d231155f2c))
* pin recorded tmux ids to their server and window name, and drop tab-separated tmux formats ([#1066](https://github.com/inkatze/planwright/issues/1066)) ([cae54f1](https://github.com/inkatze/planwright/commit/cae54f107401ab8ad4f025e5908fc612a9a8bcd4))
* **policy-guard:** admit an amendment kickoff's own push and name the real refusal ([#1065](https://github.com/inkatze/planwright/issues/1065)) ([cf12fe5](https://github.com/inkatze/planwright/commit/cf12fe59a9b76b633ec3995d258b9b092f7aa189))
* **readiness:** audit the PR head when the worktree is ahead of it ([#966](https://github.com/inkatze/planwright/issues/966)) ([8f82903](https://github.com/inkatze/planwright/commit/8f82903c3888aadc60f2012385eb24c15a37056a))
* refuse a ready flip while any check on the head is still running ([#999](https://github.com/inkatze/planwright/issues/999)) ([647f14e](https://github.com/inkatze/planwright/commit/647f14e043ada46f1a16d84b224e5c800ddcacdf))

## [0.76.0](https://github.com/inkatze/planwright/compare/v0.75.2...v0.76.0) (2026-11-14)


### Features

* **fleet:** version, capacity and stop verbs for the remote channel ([#968](https://github.com/inkatze/planwright/issues/968)) ([33337f2](https://github.com/inkatze/planwright/commit/33337f214612710bf58690396d39bd77b19a0a99))
* let an opted-in worker edit its own worktree's mise task files ([#940](https://github.com/inkatze/planwright/issues/940)) ([0707378](https://github.com/inkatze/planwright/commit/070737854b1c130010287bbdb8cd1770c460a75a))
* **mission-control:** the ledger records a done-condition and checks its triggers ([#997](https://github.com/inkatze/planwright/issues/997)) ([662b1e5](https://github.com/inkatze/planwright/commit/662b1e5cfc32f863a7eb671ed0325042da9153ee))
* raise an alarm when a program's draft PRs sit with no ready flip ([#992](https://github.com/inkatze/planwright/issues/992)) ([aa59f35](https://github.com/inkatze/planwright/commit/aa59f35740311d0d390e784cc75f0c68ab3cc84b))
* **remote-worker-rung:** machine-local host registry ([#969](https://github.com/inkatze/planwright/issues/969)) ([c68b883](https://github.com/inkatze/planwright/commit/c68b8832a800b583a9f8340a8373aef7b1e013aa))


### Bug Fixes

* **guard:** approve read-only gh, install-root reads and in-worktree edits in worker sessions ([#948](https://github.com/inkatze/planwright/issues/948)) ([c7c4e07](https://github.com/inkatze/planwright/commit/c7c4e079e494e9969c6b4c5e8dfdbe9fdf10e7ee))
* **spec-status:** count a task whose squash dropped its trailer, and keep trailers on merge ([#1060](https://github.com/inkatze/planwright/issues/1060)) ([4158d83](https://github.com/inkatze/planwright/commit/4158d83651d388dbf3788515082fe2bab4392466))
* word walk-time changelog lines so they stay true after sign-off ([#993](https://github.com/inkatze/planwright/issues/993)) ([09c7b2a](https://github.com/inkatze/planwright/commit/09c7b2a2c79fa707895ec185a3604abf63e4c730))

## [0.75.2](https://github.com/inkatze/planwright/compare/v0.75.0...v0.75.2) (2026-11-13)


### Features

* **mission-control:** launch one session on a chosen model without touching any default ([#983](https://github.com/inkatze/planwright/issues/983)) ([8f19e1b](https://github.com/inkatze/planwright/commit/8f19e1bbd315b1ab8617f8917580014194cbfdce))


### Bug Fixes

* a handover from a tmux-rung registry holder defaults to the tmux rung ([#973](https://github.com/inkatze/planwright/issues/973)) ([eb32efd](https://github.com/inkatze/planwright/commit/eb32efd05a6f9b7f5d4c4c72457378054c247240))
* claim a hub event's sequence number atomically ([#974](https://github.com/inkatze/planwright/issues/974)) ([67a4291](https://github.com/inkatze/planwright/commit/67a4291a32146816bc7e5c8197b027f940e7927d))
* **fleet:** host a headless worker's isolated step headless, never in tmux ([#945](https://github.com/inkatze/planwright/issues/945)) ([7a15fe1](https://github.com/inkatze/planwright/commit/7a15fe1947c8b00e03171eca3e4df8ef673f7cc0))
* **fleet:** waiting workers stop holding the host session bound ([#951](https://github.com/inkatze/planwright/issues/951)) ([2a98bc8](https://github.com/inkatze/planwright/commit/2a98bc8edb88671d98f6ed53ab04493897d1352c))
* let an amendment kickoff push its own branch without an operator step ([#946](https://github.com/inkatze/planwright/issues/946)) ([6d27556](https://github.com/inkatze/planwright/commit/6d27556832d10ef012445a05898b34c25155ed6d))
* **mission-control:** order hub events raised in the same second ([#952](https://github.com/inkatze/planwright/issues/952)) ([dd7ee84](https://github.com/inkatze/planwright/commit/dd7ee84c94ef8834cc113bdea6f2023b02fe0d0d))
* **policy-guard:** match the kickoff push as a run, not a mention ([#961](https://github.com/inkatze/planwright/issues/961)) ([966fb6e](https://github.com/inkatze/planwright/commit/966fb6e1207f3bc95a2beeccf8b03d72fa1df9bd))
* **policy-guard:** refuse four hidden runs of the kickoff push ([#977](https://github.com/inkatze/planwright/issues/977)) ([892f63b](https://github.com/inkatze/planwright/commit/892f63bbd788ccdb0eae9828204030c34d204e2f))
* record a wake target for a headless mission control at launch ([#972](https://github.com/inkatze/planwright/issues/972)) ([a26967b](https://github.com/inkatze/planwright/commit/a26967bb5f0859c5cb341723d098878b40ea259b))
* retire a completed stream-json worker after a short grace ([#984](https://github.com/inkatze/planwright/issues/984)) ([6353f57](https://github.com/inkatze/planwright/commit/6353f57a124c869d8a593fc84400e6e8a410809d))
* run the adopter's git hooks under the caller's locale, not LC_ALL=C ([#980](https://github.com/inkatze/planwright/issues/980)) ([eb5b4b6](https://github.com/inkatze/planwright/commit/eb5b4b632fb5db374f01f931a42601578acb58da))
* **spec-validate:** report a stale recorded anchor ([#985](https://github.com/inkatze/planwright/issues/985)) ([be8f252](https://github.com/inkatze/planwright/commit/be8f252b0adeffaa9a15ba472dfce78c24617f7e))
* **steps:** refuse misspelled step context names ([#959](https://github.com/inkatze/planwright/issues/959)) ([109f4ab](https://github.com/inkatze/planwright/commit/109f4abd8a67d7c77beae130b2fece891a467e27))
* **steps:** render every run by default ([#958](https://github.com/inkatze/planwright/issues/958)) ([cf59cd9](https://github.com/inkatze/planwright/commit/cf59cd9f03613a17c148b276b02c2b00034c2c92))
* **tests:** clear leaked worker session variables in the launch fixture ([#982](https://github.com/inkatze/planwright/issues/982)) ([62505ab](https://github.com/inkatze/planwright/commit/62505ab0106560c3ad0a44965adf361477cde922))


### Miscellaneous Chores

* skip the untagged 0.75.1 so release-please proposes 0.75.2 ([#987](https://github.com/inkatze/planwright/issues/987)) ([5e822d8](https://github.com/inkatze/planwright/commit/5e822d8ea0869bf7865a3f76d715377f356b62b0))

## [0.75.0](https://github.com/inkatze/planwright/compare/v0.74.0...v0.75.0) (2026-11-12)


### Features

* add PR-Agent as the backup hosted reviewer ([#950](https://github.com/inkatze/planwright/issues/950)) ([9e4d8a8](https://github.com/inkatze/planwright/commit/9e4d8a82c412852cad0be993997cbb6d23e34aa6))
* let the worker guard approve step-context prefixes on installed step scripts ([#971](https://github.com/inkatze/planwright/issues/971)) ([94e6ba0](https://github.com/inkatze/planwright/commit/94e6ba03acec3036acb63a11a32a145c5fa063bc))
* let workers run nice, gitleaks detect and gh release view without a prompt ([#937](https://github.com/inkatze/planwright/issues/937)) ([51c7127](https://github.com/inkatze/planwright/commit/51c71273a3bffe159972736484723cf5e141c432))
* **mission-control:** doctor flags rules that disagree with their knob and expired local overrides ([#917](https://github.com/inkatze/planwright/issues/917)) ([b1001f3](https://github.com/inkatze/planwright/commit/b1001f3e1a431561def269d99317fae08b887163))
* **mission-control:** raise due follow-ups as events on every runner pass ([#933](https://github.com/inkatze/planwright/issues/933)) ([78d48a4](https://github.com/inkatze/planwright/commit/78d48a483a8e2e345196df81d77c058b8346a81e))
* move a live session between programs (mission-control reparent) ([#943](https://github.com/inkatze/planwright/issues/943)) ([1260210](https://github.com/inkatze/planwright/commit/126021074545d49bf60901d3f876c5ec75613667))
* route every worker test and lint run through compute-route ([#939](https://github.com/inkatze/planwright/issues/939)) ([c62571c](https://github.com/inkatze/planwright/commit/c62571c823698fd68c0f9d28041550a29bc05c54))
* **spec:** amend four specs (supervision, heavy runs, main sync, worker guard) ([#932](https://github.com/inkatze/planwright/issues/932)) ([59175a1](https://github.com/inkatze/planwright/commit/59175a1135dc0a082469a34df89cb97174b330b4))
* **spec:** remote-worker-rung kickoff sign-off ([#942](https://github.com/inkatze/planwright/issues/942)) ([69b6500](https://github.com/inkatze/planwright/commit/69b65004b2f614eaae08a12c8ba213f2f8151e16))
* **sync:** merge origin/main only on a need, behind a converge_sync_main knob ([#935](https://github.com/inkatze/planwright/issues/935)) ([280049e](https://github.com/inkatze/planwright/commit/280049e9d882ad2a097add42b35969abcb98b4bb))
* the heavy-run pool becomes the default full-suite pool ([#941](https://github.com/inkatze/planwright/issues/941)) ([a38ce12](https://github.com/inkatze/planwright/commit/a38ce12888a1973da6eacc484c67b308778087f6))


### Bug Fixes

* **guard:** refuse no-op padding in worker commands before it reaches the supervisor ([#957](https://github.com/inkatze/planwright/issues/957)) ([4312198](https://github.com/inkatze/planwright/commit/4312198a660bbc3f5ea3dfdd5e2ef3377187e9b5))
* let mission control flip a PR in a program-listed repository by its own policy ([#928](https://github.com/inkatze/planwright/issues/928)) ([98f4713](https://github.com/inkatze/planwright/commit/98f47135a67de8f98eac6c65c785fda8d6948714))
* **mission-control:** panel shows only what needs the operator and counts waiting correctly ([#929](https://github.com/inkatze/planwright/issues/929)) ([4110f65](https://github.com/inkatze/planwright/commit/4110f652f886896bd742a0c8d228db4b1b6d0b78))
* **mission-control:** show a ready pull request once in the panel ([#930](https://github.com/inkatze/planwright/issues/930)) ([5a9bb70](https://github.com/inkatze/planwright/commit/5a9bb708f3d3e92405ddbe590a1f6cce5259401a))
* say when a handover successor starts without Remote Control ([#938](https://github.com/inkatze/planwright/issues/938)) ([4e6ff28](https://github.com/inkatze/planwright/commit/4e6ff2890011c9b5c4cf4ce33e05a037cc8996a6))
* stream-json workers no longer inherit the launcher's tmux context ([#934](https://github.com/inkatze/planwright/issues/934)) ([9d135bb](https://github.com/inkatze/planwright/commit/9d135bbb15f4a4c7125f38e7702cdffd59245890))

## [0.74.0](https://github.com/inkatze/planwright/compare/v0.73.1...v0.74.0) (2026-11-10)


### Features

* **mission-control:** bound live sessions host-wide across programs ([#918](https://github.com/inkatze/planwright/issues/918)) ([0fd179f](https://github.com/inkatze/planwright/commit/0fd179f2a263475849f35e57ccc2d69aa51daffe))
* **mission-control:** make a handover successor's Remote Control a setting ([#925](https://github.com/inkatze/planwright/issues/925)) ([9eaa8e5](https://github.com/inkatze/planwright/commit/9eaa8e542b12ff641eeb84ca59dee87c7935e4a0))
* route test and lint runs to a configured compute host ([#922](https://github.com/inkatze/planwright/issues/922)) ([fb99c3c](https://github.com/inkatze/planwright/commit/fb99c3c2aad18b5ab435011a3de6e1db1ce86671))


### Bug Fixes

* accept the logical spec-anchor form in the readiness sign-off check ([#924](https://github.com/inkatze/planwright/issues/924)) ([bbb7566](https://github.com/inkatze/planwright/commit/bbb756680823879e39409671d3b72e69feb5c2e9))
* make the worker guard test suites hermetic inside a worker session ([#927](https://github.com/inkatze/planwright/issues/927)) ([36e9e66](https://github.com/inkatze/planwright/commit/36e9e66b03e595da3494eeb8626a4417fb2664ba))
* **mission-control:** paint panel cards edge to edge, name sessions in the panel ([#911](https://github.com/inkatze/planwright/issues/911)) ([e7e8501](https://github.com/inkatze/planwright/commit/e7e850144965de1fd718f33c5bc309260f79a800))

## [0.73.1](https://github.com/inkatze/planwright/compare/v0.73.0...v0.73.1) (2026-11-09)


### Bug Fixes

* **security:** stop recommending wildcard path allow rules ([#862](https://github.com/inkatze/planwright/issues/862)) ([2f487e6](https://github.com/inkatze/planwright/commit/2f487e6987f8b9d4562d4c10b1edb775f9382eaa))

## [0.73.0](https://github.com/inkatze/planwright/compare/v0.72.0...v0.73.0) (2026-11-09)


### Features

* **mission-control:** plain readouts, a status strip and a flicker-free Prop pal ([#908](https://github.com/inkatze/planwright/issues/908)) ([b1a904e](https://github.com/inkatze/planwright/commit/b1a904ee9cff346b5aaf36e0e97f45d8c9848a0c))


### Bug Fixes

* **guard:** mission-control settings screen matches posture by path, not stem ([#905](https://github.com/inkatze/planwright/issues/905)) ([12d4300](https://github.com/inkatze/planwright/commit/12d43004d568abd979d35d11375eb6fd2478dd0b))
* **mission-control:** runner watchers survive a removed scratch TMPDIR ([#909](https://github.com/inkatze/planwright/issues/909)) ([9e3637a](https://github.com/inkatze/planwright/commit/9e3637ad0a231119032c99bb7baef32c76f86095))
* **worker:** stop spelling-only permission prompts for workers ([#907](https://github.com/inkatze/planwright/issues/907)) ([e0c356d](https://github.com/inkatze/planwright/commit/e0c356d8e3b8913cb546a151faa012678ed95e2b))

## [0.72.0](https://github.com/inkatze/planwright/compare/v0.71.0...v0.72.0) (2026-11-09)


### Features

* **mission-control:** a throughput duty that measures where the fleet's time goes ([#899](https://github.com/inkatze/planwright/issues/899)) ([9d0aab0](https://github.com/inkatze/planwright/commit/9d0aab083f4004a1feddc9218b29788824015eea))
* **mission-control:** an attended hub in tmux hands over itself ([#902](https://github.com/inkatze/planwright/issues/902)) ([ee86687](https://github.com/inkatze/planwright/commit/ee866875410fbccec04a78fe2a62e774113cafc1))
* **mission-control:** audit the setup a hub inherits, and warn on per-call backend overrides ([#875](https://github.com/inkatze/planwright/issues/875)) ([a92aca9](https://github.com/inkatze/planwright/commit/a92aca9c66d28227177325504ef0abea7a138a3c))
* **mission-control:** high-fidelity panel with animated Prop pal and instrument pictures ([#903](https://github.com/inkatze/planwright/issues/903)) ([7dcbbe0](https://github.com/inkatze/planwright/commit/7dcbbe0896475bfba7cba110e71ea1b9a4e46671))
* **mission-control:** hold launches near the usage limit and resume the work at the reset ([#890](https://github.com/inkatze/planwright/issues/890)) ([8607ef7](https://github.com/inkatze/planwright/commit/8607ef709ef43917db2666b51bf16e17be1a24cb))


### Bug Fixes

* **fleet:** workers get the installed plugin root and never background jobs on stream-json ([#894](https://github.com/inkatze/planwright/issues/894)) ([5a364a1](https://github.com/inkatze/planwright/commit/5a364a1fca59d6feb0c3dbded3bb7f2d2626b855))

## [0.71.0](https://github.com/inkatze/planwright/compare/v0.70.0...v0.71.0) (2026-11-08)


### Features

* **fleet:** write the usage mirror from Claude Code's rate-limit fields ([#863](https://github.com/inkatze/planwright/issues/863)) ([44221d6](https://github.com/inkatze/planwright/commit/44221d6aec7afab5eb91b07ca44c0fac3486c0eb))
* **mission-control:** a health line in the panel for what the duties miss ([#889](https://github.com/inkatze/planwright/issues/889)) ([ab8f4c8](https://github.com/inkatze/planwright/commit/ab8f4c854a8d896449684dd7b49a3f9b8dc629bc))
* **mission-control:** check the posture before work and launches, and derive the pre-approval list ([#844](https://github.com/inkatze/planwright/issues/844)) ([8cfd9b1](https://github.com/inkatze/planwright/commit/8cfd9b134090477221e1bc4ed524fc07360f93e3))
* **mission-control:** escalate stuck mission controls and relay the operator's answer ([#893](https://github.com/inkatze/planwright/issues/893)) ([398c494](https://github.com/inkatze/planwright/commit/398c494aa96ac2469c6b86f190f3af9743015a6d))
* **mission-control:** panel cockpit row and Prop pal mascot ([#897](https://github.com/inkatze/planwright/issues/897)) ([5f12ba9](https://github.com/inkatze/planwright/commit/5f12ba91a9ae3bc1dc6e13723d854145b7715208))
* **mission-control:** report only what the operator is owed, by default ([#884](https://github.com/inkatze/planwright/issues/884)) ([2d5256d](https://github.com/inkatze/planwright/commit/2d5256da8ac4617dd3d0a4b6f0387facf6b071b3))
* **spend:** measure where the fleet's tokens go and record spend per unit ([#892](https://github.com/inkatze/planwright/issues/892)) ([2a8af48](https://github.com/inkatze/planwright/commit/2a8af48a3fc47c39afb072cf63ef9d5c9a59bc84))


### Bug Fixes

* list mc-escalate.sh and mc-inbox.sh report in the mission-control verbs ([#898](https://github.com/inkatze/planwright/issues/898)) ([9483d91](https://github.com/inkatze/planwright/commit/9483d914397af534e757d3a9c5e96a77c91c6f34))
* **mission-control:** a released mission-control session ends itself ([#874](https://github.com/inkatze/planwright/issues/874)) ([ea80eac](https://github.com/inkatze/planwright/commit/ea80eac01e45a1e7759a198ac2635d2a1d36c2aa))
* **mission-control:** a takeover confirms the old session's process exited ([#888](https://github.com/inkatze/planwright/issues/888)) ([24ebd4d](https://github.com/inkatze/planwright/commit/24ebd4dc26f5eb7a249848bcaa465d43125e4fb2))

## [0.70.0](https://github.com/inkatze/planwright/compare/v0.69.0...v0.70.0) (2026-11-08)


### Features

* **fleet:** run tests on a remote host over SSH, and draft the remote worker rung ([#871](https://github.com/inkatze/planwright/issues/871)) ([0538fbe](https://github.com/inkatze/planwright/commit/0538fbee07765a7e9d44c394884b57d38f256d43))
* **release:** fail a scheduled check when a merged release stays unpublished ([#882](https://github.com/inkatze/planwright/issues/882)) ([b510186](https://github.com/inkatze/planwright/commit/b510186efd68909462817ef8e97c5c86964b8156))


### Bug Fixes

* **mission-control:** handover readers, successor docs, immediate permission prompts ([#865](https://github.com/inkatze/planwright/issues/865)) ([e8772d2](https://github.com/inkatze/planwright/commit/e8772d2b29619cdbdb26667dbac8dade0576a121))
* **mission-control:** the panel's waiting count shows only what waits on you ([#867](https://github.com/inkatze/planwright/issues/867)) ([3017dbe](https://github.com/inkatze/planwright/commit/3017dbeffa409100b39e1077c8a92721374f4639))
* **worker-guard:** deny only the mise paths mise loads ([#877](https://github.com/inkatze/planwright/issues/877)) ([4e35a0f](https://github.com/inkatze/planwright/commit/4e35a0ffb922f997240a97b30255c180bc6211df))

## [0.69.0](https://github.com/inkatze/planwright/compare/v0.68.0...v0.69.0) (2026-11-07)


### Features

* **policy-guard:** let a kickoff session push its own spec branch ([#866](https://github.com/inkatze/planwright/issues/866)) ([ac910dd](https://github.com/inkatze/planwright/commit/ac910ddb2ad842fa5c71bf09a40e044078fe0756))


### Bug Fixes

* **fleet:** close requests a finished stream-json worker left waiting ([#842](https://github.com/inkatze/planwright/issues/842)) ([da91fd7](https://github.com/inkatze/planwright/commit/da91fd7d9ebaec49d0128e31feac2ea7c685811a))

## [0.68.0](https://github.com/inkatze/planwright/compare/v0.67.1...v0.68.0) (2026-11-07)


### ⚠ BREAKING CHANGES

* **mission-control:** start launched mission-control sessions in auto mode ([#859](https://github.com/inkatze/planwright/issues/859))

### Features

* **main-currency:** let launched sessions fast-forward the primary checkout's default branch ([#854](https://github.com/inkatze/planwright/issues/854)) ([eb0346c](https://github.com/inkatze/planwright/commit/eb0346cc195ee8ba6dd80f09f8fad8ea44f9c60a))
* **mission-control:** start launched mission-control sessions in auto mode ([#859](https://github.com/inkatze/planwright/issues/859)) ([e80037f](https://github.com/inkatze/planwright/commit/e80037f9a968662b50026d3b3d4759f8124c721e))


### Bug Fixes

* **fleet:** give workers a short, private TMPDIR outside ~/.claude ([#855](https://github.com/inkatze/planwright/issues/855)) ([40dcc8f](https://github.com/inkatze/planwright/commit/40dcc8f58e88ce4171a00574d4583c8476edef2c))
* **mission-control:** live in-flight count, no self-handover prompt, /mc-panel toggles ([#848](https://github.com/inkatze/planwright/issues/848)) ([aaa02bb](https://github.com/inkatze/planwright/commit/aaa02bb6692bcc464d6d9977cb8ad0267bec70db))

## [0.67.1](https://github.com/inkatze/planwright/compare/v0.67.0...v0.67.1) (2026-11-06)


### Bug Fixes

* **orchestrate:** dispatch through the resolved backend, never a silent tmux worker ([#853](https://github.com/inkatze/planwright/issues/853)) ([b90590d](https://github.com/inkatze/planwright/commit/b90590d3b06d69b181191eb998813377c8e5c113))

## [0.67.0](https://github.com/inkatze/planwright/compare/v0.66.0...v0.67.0) (2026-11-06)


### ⚠ BREAKING CHANGES

* **policy-guard:** a tower, whether launched with the tower profile or marked by the plugin, is now refused git checkout, git switch, and git reset in every form (path restores and reset --soft included), git branch -m, -M, -c, -C, --move, and --copy, git worktree add -B, git symbolic-ref with two names or -d, a git fetch into a local branch (a bare, heads/, or refs/heads/ destination, --refmap, --stdin, or any expansion in the fetch), gh pr checkout, gh pr co, gh repo sync, and every git stash form but list and show, in every checkout, its own included, and git aliases expanding to checkout, switch, symbolic-ref, fetch, or stash.

### Features

* **human-gates:** name the relayed kickoff's spec-branch push in the gate list ([#851](https://github.com/inkatze/planwright/issues/851)) ([dded08a](https://github.com/inkatze/planwright/commit/dded08acb5207c7547b63bd4d32826c3ba15592c))
* **mission-control:** launch repository-changing sessions in their own worktrees ([#843](https://github.com/inkatze/planwright/issues/843)) ([bd4c326](https://github.com/inkatze/planwright/commit/bd4c326b9a06ad535daa83b4f69bc7bab0ab8cb4))
* **mission-control:** turn the panel on in every mission-control session with no setup ([#839](https://github.com/inkatze/planwright/issues/839)) ([1fc7428](https://github.com/inkatze/planwright/commit/1fc7428bd0b21f9f0aad553203b1f15f4f7bad43))
* **policy-guard:** deny every branch-moving and stash-writing act to the tower ([#837](https://github.com/inkatze/planwright/issues/837)) ([bfdafd9](https://github.com/inkatze/planwright/commit/bfdafd9856c374d8cc44fa112635e69195a2276a))
* **ready-guard:** let mergeable green PRs behind main go ready; spec-only PRs skip code review ([#852](https://github.com/inkatze/planwright/issues/852)) ([199b3e7](https://github.com/inkatze/planwright/commit/199b3e7c78c3f33a968441c29f5fdfa65ff00259))


### Bug Fixes

* **fleet:** surface overdue prompts, settle dead workers, retire row-less sessions, own TMPDIRs ([#841](https://github.com/inkatze/planwright/issues/841)) ([ca49081](https://github.com/inkatze/planwright/commit/ca490813d4fa48851741b6c337201c944a92a1bc))
* **mission-control:** accept the default source map back on first run; record five observations ([#845](https://github.com/inkatze/planwright/issues/845)) ([3fa7f96](https://github.com/inkatze/planwright/commit/3fa7f9698f58eeabca75eaa0e3da7a8b6550cb8e))
* **mission-control:** never stall every session on a question to the operator ([#840](https://github.com/inkatze/planwright/issues/840)) ([36ba59e](https://github.com/inkatze/planwright/commit/36ba59e8e6ba0eea488a4932fffaaa8e4ad5e8c5))
* **mission-control:** notice planwright updates and warn when a script runs from an older copy ([#847](https://github.com/inkatze/planwright/issues/847)) ([99048d0](https://github.com/inkatze/planwright/commit/99048d0825682fef4d7c24806980cd3c2cd8dfbe))
* **policy-guard:** let a worker sync its own PR branch from an older flight or a primary launch ([#856](https://github.com/inkatze/planwright/issues/856)) ([cade4ab](https://github.com/inkatze/planwright/commit/cade4aba25ac4811d111074173b492ebff76f611))


### Performance Improvements

* **tests:** profile the slowest shell tests and cut two per-process costs ([#825](https://github.com/inkatze/planwright/issues/825)) ([d100762](https://github.com/inkatze/planwright/commit/d10076211e609b607d94237f8c408b41ffb7f04c))

## [0.66.0](https://github.com/inkatze/planwright/compare/v0.65.0...v0.66.0) (2026-11-05)


### Features

* **fleet:** read usage from the status-line mirror and let a limit be off ([#836](https://github.com/inkatze/planwright/issues/836)) ([7d97218](https://github.com/inkatze/planwright/commit/7d972185bbfc06925f6b4b80a832b092f24fb456))
* **mission-control:** ask only what the operator can answer in the first run ([#822](https://github.com/inkatze/planwright/issues/822)) ([d950cda](https://github.com/inkatze/planwright/commit/d950cda4d66aae3dc90ece1ddbbcffd8d7d0b379))
* **mission-control:** catch a skipped verification cadence at readiness ([#834](https://github.com/inkatze/planwright/issues/834)) ([0485f4a](https://github.com/inkatze/planwright/commit/0485f4a8d441168a88078748b41e40c1c219ec18))
* **mission-control:** propose the setting behind a repeated guard refusal ([#835](https://github.com/inkatze/planwright/issues/835)) ([a9084f7](https://github.com/inkatze/planwright/commit/a9084f74298389f3a4cbbe33e9ca72662d4bfa8d))
* **substrate:** run bake-off B for the hook tier ([#815](https://github.com/inkatze/planwright/issues/815)) ([83a4713](https://github.com/inkatze/planwright/commit/83a4713788558b6aedc6be66087be96d2e5d1c71))


### Bug Fixes

* **fleet:** attribute mission-control launches and re-run a stale window lock after publish ([#830](https://github.com/inkatze/planwright/issues/830)) ([69ffe4b](https://github.com/inkatze/planwright/commit/69ffe4bea0f453c7a3fc5f274dda97c968ec196e))
* **mission-control:** hand over config writes when another tool renders the overlay ([#832](https://github.com/inkatze/planwright/issues/832)) ([857d66d](https://github.com/inkatze/planwright/commit/857d66d16ebbda8a3a633f10d4e8ddc40a7ec16d))
* **mission-control:** make the panel reopenable with /mc-panel ([#828](https://github.com/inkatze/planwright/issues/828)) ([db7e669](https://github.com/inkatze/planwright/commit/db7e6691ed6d49448222cf96f44e86b5d990a6d6))
* **mission-control:** start the panel's readings when its command is refused ([#831](https://github.com/inkatze/planwright/issues/831)) ([02c68fe](https://github.com/inkatze/planwright/commit/02c68fefca7a4488740bc0d1206595f88cd07885))
* **spec-draft:** use a comma, not an em dash, in the extend-mode commit template ([#838](https://github.com/inkatze/planwright/issues/838)) ([bb15017](https://github.com/inkatze/planwright/commit/bb15017e7aac7feb412433635c1ce8218664ab11))

## [0.65.0](https://github.com/inkatze/planwright/compare/v0.64.0...v0.65.0) (2026-11-04)


### Features

* **comment-budget:** the audit counts function descriptions and more reason phrasings ([#807](https://github.com/inkatze/planwright/issues/807)) ([183f3ce](https://github.com/inkatze/planwright/commit/183f3ce844c24f016bc058b7887c0f23a7fce08d))
* **mission-control:** add the behavioral eval suite and its ready-flip cadence ([#806](https://github.com/inkatze/planwright/issues/806)) ([b5045d4](https://github.com/inkatze/planwright/commit/b5045d42733bdf7301b7ddd37e56c56ddc570a3a))
* **mission-control:** show reviews at a glance in the panel ([#809](https://github.com/inkatze/planwright/issues/809)) ([6862c17](https://github.com/inkatze/planwright/commit/6862c17f93f443cd39204440e9250b9e20fc625f))
* **worker-profile:** static read-only allow set, first-push rule, and file-tool path denies ([#808](https://github.com/inkatze/planwright/issues/808)) ([4387acb](https://github.com/inkatze/planwright/commit/4387acb3ea7a13961c05c3204f313def7de0f0c6))

## [0.64.0](https://github.com/inkatze/planwright/compare/v0.63.0...v0.64.0) (2026-11-03)


### Features

* **execute-task:** run every full local suite through a detached, start-verified helper ([#803](https://github.com/inkatze/planwright/issues/803)) ([eab10c1](https://github.com/inkatze/planwright/commit/eab10c1284d75d49a152b4c25004e4f58c31f239))
* **skills:** add the mission-control skill ([#796](https://github.com/inkatze/planwright/issues/796)) ([a2d0ba0](https://github.com/inkatze/planwright/commit/a2d0ba03cfdec1ba6c7dbca53eaac8d0c5c8dd0e))
* **substrate:** run bake-off A for the adopter-runtime tiers ([#800](https://github.com/inkatze/planwright/issues/800)) ([d783b56](https://github.com/inkatze/planwright/commit/d783b568a1f4356bf6f44113f84cd919bfc55985))

## [0.63.0](https://github.com/inkatze/planwright/compare/v0.62.0...v0.63.0) (2026-11-03)


### Features

* **cards:** add the ML/LLM engineering and evals discipline card ([#728](https://github.com/inkatze/planwright/issues/728)) ([b01890a](https://github.com/inkatze/planwright/commit/b01890a1c114152d107686cd6aee98bf82922408))
* **ci:** size the Linux shard matrix from the predicted suite time ([#779](https://github.com/inkatze/planwright/issues/779)) ([3997515](https://github.com/inkatze/planwright/commit/3997515e1abd59ea25a24a7dd1a92acf236d7331))
* **fleet:** mark a worker working again on its first tool use after a stop ([#725](https://github.com/inkatze/planwright/issues/725)) ([8f9d6ba](https://github.com/inkatze/planwright/commit/8f9d6ba3b4ab6042bd7bcae862356d8a3db904f1))
* **fleet:** relaunch a live stream-json worker under the current profile ([#786](https://github.com/inkatze/planwright/issues/786)) ([c473ae7](https://github.com/inkatze/planwright/commit/c473ae7f66db23f53aaea07737a8274d3d53e730))
* **fleet:** start tmux task workers from a confined launch-time brief ([#731](https://github.com/inkatze/planwright/issues/731)) ([fd12879](https://github.com/inkatze/planwright/commit/fd128797ac836f2948c307691265ca366401d829))
* **flight:** keep a parked flight's partial record private beside its brief ([#727](https://github.com/inkatze/planwright/issues/727)) ([64bb6a7](https://github.com/inkatze/planwright/commit/64bb6a76d13cda03e9e13ef104173d4e4ca3be23))
* **guards:** add the comment-block budget guard ([#742](https://github.com/inkatze/planwright/issues/742)) ([e55adaf](https://github.com/inkatze/planwright/commit/e55adaf6f494b215083208ec0b00d91b2e885f94))
* **guards:** add the count-versus-list and test-vacuity checks ([#775](https://github.com/inkatze/planwright/issues/775)) ([6ba7a63](https://github.com/inkatze/planwright/commit/6ba7a635238b5e85515b561995799a280e1d94dd))
* **guards:** add the shell rule set and emitter output linting ([#778](https://github.com/inkatze/planwright/issues/778)) ([345b448](https://github.com/inkatze/planwright/commit/345b4487f6839f00c9f6e92694101b17bbdffa5c))
* **inception:** add the review-cycle seam and the Notion reference adapter ([#730](https://github.com/inkatze/planwright/issues/730)) ([c604305](https://github.com/inkatze/planwright/commit/c604305bc47018b5edbf8de471b86a95d9acbef3))
* **inception:** add the venture gate and graduation ([#741](https://github.com/inkatze/planwright/issues/741)) ([dc1a70a](https://github.com/inkatze/planwright/commit/dc1a70aca788f068b983cde63345b28bc519a0e2))
* **inception:** Cowork bridge and environment detection ([#732](https://github.com/inkatze/planwright/issues/732)) ([a541070](https://github.com/inkatze/planwright/commit/a54107080472bd3ba58fd415e5bc89dbbdf212ac))
* **inception:** read graduated venture seeds in /spec-draft and route pitches up ([#764](https://github.com/inkatze/planwright/issues/764)) ([b6907bf](https://github.com/inkatze/planwright/commit/b6907bf3877e06f57e4e04a16d7805d4ebd09a26))
* **mission-control:** add autonomy calibration, proposals, shadow mode and the self-audit ([#750](https://github.com/inkatze/planwright/issues/750)) ([15da58f](https://github.com/inkatze/planwright/commit/15da58fde424eeeb2963fd34d46d99a180829895))
* **mission-control:** add compaction handover and succession ([#753](https://github.com/inkatze/planwright/issues/753)) ([8ec55fb](https://github.com/inkatze/planwright/commit/8ec55fbaf27b126e47c8604aa62cb88fa0ee9f6c))
* **mission-control:** add the default duties ([#755](https://github.com/inkatze/planwright/issues/755)) ([0daca3f](https://github.com/inkatze/planwright/commit/0daca3f903a5cc930b4175d30621dadc0a46bebe))
* **mission-control:** add the knowledge base, ledgers and undo ([#747](https://github.com/inkatze/planwright/issues/747)) ([3c4891e](https://github.com/inkatze/planwright/commit/3c4891e5817ad76cea948e1dd337ec0d4ae624f7))
* **mission-control:** add the launcher across session kinds ([#751](https://github.com/inkatze/planwright/issues/751)) ([42e3e3f](https://github.com/inkatze/planwright/commit/42e3e3f1fb66c1d5026486e97adfcf8ecd8f9ab0))
* **mission-control:** add the panel mod ([#749](https://github.com/inkatze/planwright/issues/749)) ([c7428a3](https://github.com/inkatze/planwright/commit/c7428a3c39cda0d9f28c67c330635964ab719be0))
* **mission-control:** add the program and duty catalog seams ([#721](https://github.com/inkatze/planwright/issues/721)) ([1278d0f](https://github.com/inkatze/planwright/commit/1278d0f184d85e36675ac53900ab230a2860fe80))
* **mission-control:** add the rule store ([#744](https://github.com/inkatze/planwright/issues/744)) ([dd70b1a](https://github.com/inkatze/planwright/commit/dd70b1a0abf1cffd20027c45d9a0af047432036e))
* **mission-control:** add the watcher runner, source snapshots and budget ([#745](https://github.com/inkatze/planwright/issues/745)) ([f37ff63](https://github.com/inkatze/planwright/commit/f37ff63bbb1eb3458e9121b407ce1c69dc34135f))
* **mission-control:** name every session's stall states and reclaim worktrees safely ([#754](https://github.com/inkatze/planwright/issues/754)) ([7949434](https://github.com/inkatze/planwright/commit/7949434daaef04132011030beeace1b17898b089))
* **obs-record:** refuse duplicate observations and review fragments before commit ([#777](https://github.com/inkatze/planwright/issues/777)) ([13a74a0](https://github.com/inkatze/planwright/commit/13a74a0ce49fdb56b25e2dba850350a5bf3ab8f0))
* **orchestrate-state:** derive each task from its own repository ([#770](https://github.com/inkatze/planwright/issues/770)) ([2a74947](https://github.com/inkatze/planwright/commit/2a74947060179cd6ba94a56ba1f9fa91e51c5451))
* **review:** add miss-ledger tokens for the audit's categories ([#735](https://github.com/inkatze/planwright/issues/735)) ([a4ac951](https://github.com/inkatze/planwright/commit/a4ac9516e1e9a73866097a1137e59a5282924921))
* **run-tests:** end a test file that runs past a per-file deadline ([#790](https://github.com/inkatze/planwright/issues/790)) ([30ed5b3](https://github.com/inkatze/planwright/commit/30ed5b3cf8fab179ee61edfcd7a510fc4a1d8716))
* **script-invocation:** check prose invocations against script usage headers ([#776](https://github.com/inkatze/planwright/issues/776)) ([20da3ae](https://github.com/inkatze/planwright/commit/20da3ae4303117291c664712ae20480dbbdda903))
* **scripts:** freeze script entry points behind a recorded-fixture guard ([#722](https://github.com/inkatze/planwright/issues/722)) ([f091255](https://github.com/inkatze/planwright/commit/f09125593545a05a59685e539696ec64175d022d))
* **skills:** teach spec-draft, execute-task and resume about per-task repositories ([#787](https://github.com/inkatze/planwright/issues/787)) ([d976657](https://github.com/inkatze/planwright/commit/d9766578659f03492922cf549a596d698881eab4))
* **spec-location:** add the work-repository registry ([#757](https://github.com/inkatze/planwright/issues/757)) ([200266c](https://github.com/inkatze/planwright/commit/200266c5b2f366fed646d85b34bf15d9c432e929))
* **spec-location:** dispatch from a holder into each task's work repository ([#791](https://github.com/inkatze/planwright/issues/791)) ([4fd6ea6](https://github.com/inkatze/planwright/commit/4fd6ea66fbc353f344b04d66beedd68756845075))
* **spec-validate:** validate format-version 3 and give it version 2 behavior in keyed scripts ([#765](https://github.com/inkatze/planwright/issues/765)) ([514dbb8](https://github.com/inkatze/planwright/commit/514dbb8fdbe0ef0f0fb85838e9bf4463f5d6433e))
* **spec:** extend custom-spec-location with the reverse registry and holder dispatch ([#740](https://github.com/inkatze/planwright/issues/740)) ([28f0df0](https://github.com/inkatze/planwright/commit/28f0df0027ed5fa4f52f1887cd7597dd1eaf8e5d))
* **spec:** extend invariant-tasks with per-task repositories ([#737](https://github.com/inkatze/planwright/issues/737)) ([a9ee2a6](https://github.com/inkatze/planwright/commit/a9ee2a665effce052fa6f0b70c50aead5f520252))
* **spec:** extend tower-comms with the queue changes mission control needs ([#739](https://github.com/inkatze/planwright/issues/739)) ([3943419](https://github.com/inkatze/planwright/commit/3943419cdf7d07c61b63033a0eaea785ca2b754e))
* **spec:** mission-control kickoff sign-off ([#716](https://github.com/inkatze/planwright/issues/716)) ([63b45ad](https://github.com/inkatze/planwright/commit/63b45adca2a69ec939102950e98bed5e2bc234a4))
* **substrate:** add the bake-off harness and the verdict guards ([#788](https://github.com/inkatze/planwright/issues/788)) ([dd83621](https://github.com/inkatze/planwright/commit/dd836219d55279887a8e3e35b92c706d33f21088))
* **tower-comms:** add picklist windows and the two reviewable item kinds ([#758](https://github.com/inkatze/planwright/issues/758)) ([7435669](https://github.com/inkatze/planwright/commit/743566946344a45faf390cad9117c0b158e659e1))
* **tower-comms:** batch queue hand-overs by subject ([#771](https://github.com/inkatze/planwright/issues/771)) ([3448c62](https://github.com/inkatze/planwright/commit/3448c6212e86fc60fe338401de6a6fd03dc9fda0))
* **tower-comms:** scorecard breakout, review replies in the tower loop, and queue docs ([#789](https://github.com/inkatze/planwright/issues/789)) ([9b373c8](https://github.com/inkatze/planwright/commit/9b373c88fb95e540dbb0aee54c5618273b34af7d))
* **tower-queue:** read operator presence from a producer marker first ([#763](https://github.com/inkatze/planwright/issues/763)) ([d3284d3](https://github.com/inkatze/planwright/commit/d3284d340ab69313d25d04caec9ebd0b71b98bbd))
* **worker-guard:** give each worker a scratch root and approve writes inside it ([#743](https://github.com/inkatze/planwright/issues/743)) ([6f31d35](https://github.com/inkatze/planwright/commit/6f31d355a81b7ad0c9bf42a3bfef8f6d3276f921))
* **worker-guard:** log every allow decision to a hashed audit log ([#785](https://github.com/inkatze/planwright/issues/785)) ([489aa04](https://github.com/inkatze/planwright/commit/489aa047afe986e9571a8edcbf94f8d830314207))


### Bug Fixes

* **ci:** allowlist the tower-comms fixture tokens on main so every PR's secret scan passes ([#760](https://github.com/inkatze/planwright/issues/760)) ([aa27a9d](https://github.com/inkatze/planwright/commit/aa27a9d81bb13c6734159a3bd8f88692b827ef30))
* **githooks:** wire fresh worktrees to the tracked hooks path ([#723](https://github.com/inkatze/planwright/issues/723)) ([17eb7ce](https://github.com/inkatze/planwright/commit/17eb7ce79b5ac03f8cf5bfafbee62ed25de05f6a))
* **inception:** stop gitleaks skipping screened temp files with archive-like names ([#768](https://github.com/inkatze/planwright/issues/768)) ([7e23041](https://github.com/inkatze/planwright/commit/7e230410afb04e9eb260239700719b92b83879ef))
* make the shell tests and mission-control scripts work on macOS and Alpine ([#759](https://github.com/inkatze/planwright/issues/759)) ([6c5d61d](https://github.com/inkatze/planwright/commit/6c5d61d6ba7f6599ecb9154851d71006ce0dfa6f))
* **mission-control:** bring the rule store's header under the comment budget ([#748](https://github.com/inkatze/planwright/issues/748)) ([e048ff6](https://github.com/inkatze/planwright/commit/e048ff63ccd5a2a3061d9c9b7e277fe167a444c9))
* **mission-control:** keep a vanished watcher's cmdline read off stderr ([#762](https://github.com/inkatze/planwright/issues/762)) ([830af0f](https://github.com/inkatze/planwright/commit/830af0f447389c7ada194d02dfb3933c50bb3d43))
* **run-tests:** stop with exit 2 when the scratch directory breaks mid-run ([#784](https://github.com/inkatze/planwright/issues/784)) ([a853fd9](https://github.com/inkatze/planwright/commit/a853fd9047faf919922c566eab04aff260567912))
* **tests:** scope the tmux harness timer check to its own process ([#761](https://github.com/inkatze/planwright/issues/761)) ([3b60d30](https://github.com/inkatze/planwright/commit/3b60d30ebce5320d4d3f355f5a7743eced080331))
* **tower-comms:** apply the operator's rulings on picklist defaults and the mission-control token ([#769](https://github.com/inkatze/planwright/issues/769)) ([1eb0827](https://github.com/inkatze/planwright/commit/1eb08273aa80c4bf849f86397c145077cc30113e))


### Performance Improvements

* **worker-command-guard:** count `$` in linear time on bash 3.2 ([#767](https://github.com/inkatze/planwright/issues/767)) ([b4302a2](https://github.com/inkatze/planwright/commit/b4302a25739f13ea4e4ae7bd5c3994bfbdc243f4))

## [0.62.0](https://github.com/inkatze/planwright/compare/v0.61.0...v0.62.0) (2026-10-20)


### ⚠ BREAKING CHANGES

* **tower:** a tower whose policy guard runs (a profile launch) is now refused, beyond the deny list's globs, git reset --hard, filter-branch, filter-repo, a forced branch, update-ref, the forced, detached, and protected-branch worktree forms in every spelling the guard reads, git aliases expanding to reset, branch, worktree, update-ref, or filter-branch, and every listed GitHub MCP write tool, update_pull_request included whatever its arguments.
* **tower:** run the tower profile's hooks under --settings ([#680](https://github.com/inkatze/planwright/issues/680))

### Features

* **checks:** flag skill instructions that run bash scripts through sh ([#704](https://github.com/inkatze/planwright/issues/704)) ([6adf6dc](https://github.com/inkatze/planwright/commit/6adf6dc67bccbcaec143b123c9be3a0bdac96a99))
* **custom-steps:** add the check:steps guard ([#683](https://github.com/inkatze/planwright/issues/683)) ([6d42199](https://github.com/inkatze/planwright/commit/6d421997541bd8c7d8b26916cf7e7de2abc810d2))
* **custom-steps:** wire pools, reuse, re-fire, and resume into /execute-task ([#687](https://github.com/inkatze/planwright/issues/687)) ([f06e8ff](https://github.com/inkatze/planwright/commit/f06e8ff6bec3af30773e2ee0da63a3299bee7dd2))
* **fleet:** addressable session names and profile delivery at the seams ([#707](https://github.com/inkatze/planwright/issues/707)) ([644735a](https://github.com/inkatze/planwright/commit/644735a279d2715af6cbb63f0ebe316eb30552dc))
* **flight:** keep a sensitive ask private behind a public summary ([#695](https://github.com/inkatze/planwright/issues/695)) ([b03e51b](https://github.com/inkatze/planwright/commit/b03e51b631be7b42f064bdb94c78c8bd018277e6))
* **guards:** request reviewers without leaving a draft PR un-drafted ([#686](https://github.com/inkatze/planwright/issues/686)) ([f4d3088](https://github.com/inkatze/planwright/commit/f4d308800d2b4d5b45a33d0adefb2d9cbd174687))
* **human-gates:** the prose sweep and the purge list ([#693](https://github.com/inkatze/planwright/issues/693)) ([a7e0824](https://github.com/inkatze/planwright/commit/a7e082456e377c4b05191ab8a782b008b6c1fb04))
* **inception:** add the six remaining core discipline cards ([#685](https://github.com/inkatze/planwright/issues/685)) ([2aa1af4](https://github.com/inkatze/planwright/commit/2aa1af4ae0207ed49f745684d119c5edb12944e6))
* **inception:** add the venture registry, status view, and portfolio ([#706](https://github.com/inkatze/planwright/issues/706)) ([4594521](https://github.com/inkatze/planwright/commit/4594521ef0fa82318e8333deb2a281a8b8eef9b7))
* **inception:** run the persona fan-out with blind synthesis and typed gates ([#698](https://github.com/inkatze/planwright/issues/698)) ([a1887a4](https://github.com/inkatze/planwright/commit/a1887a49acb2230d531d0446fd539ecc1ee97a46))
* **inception:** run venture validation tasks under the venture-task contract ([#697](https://github.com/inkatze/planwright/issues/697)) ([3383e1f](https://github.com/inkatze/planwright/commit/3383e1fae8b7aa20808ceca5517cb3954e8d2a7a))
* **instruction-budget:** diet the review skills and charge their nested chain ([#702](https://github.com/inkatze/planwright/issues/702)) ([5d6057e](https://github.com/inkatze/planwright/commit/5d6057e3e8e47a71fe56d09ddefc42ca99d8f4e4))
* **observations:** store follows the spec root, named targets ([#682](https://github.com/inkatze/planwright/issues/682)) ([1e62414](https://github.com/inkatze/planwright/commit/1e62414cd6158e1c6578fb0e4740b4f4a9622e80))
* **quota:** classify worker deaths on every completion reader ([#700](https://github.com/inkatze/planwright/issues/700)) ([e5bba33](https://github.com/inkatze/planwright/commit/e5bba335938100d4da4efa8cc75c66e60c0895e0))
* **resume:** add a tower mode over the shared flight sweep ([#699](https://github.com/inkatze/planwright/issues/699)) ([8417b24](https://github.com/inkatze/planwright/commit/8417b247c7c7157cbd239d1d636d382e189979b9))
* **review:** add the handoff bundle builder and the review gate scripts ([#703](https://github.com/inkatze/planwright/issues/703)) ([f560ded](https://github.com/inkatze/planwright/commit/f560ded17d66fd384ecfcbd400e1589320389bc4))
* **review:** define blind review and guard the miss ledger ([#710](https://github.com/inkatze/planwright/issues/710)) ([fc7200d](https://github.com/inkatze/planwright/commit/fc7200df1d856a8fc9cbb0da3866aa24812e9aed))
* **spec-kickoff:** run the pre-spec-ready-flip point before the spec PR flip ([#701](https://github.com/inkatze/planwright/issues/701)) ([1bdda18](https://github.com/inkatze/planwright/commit/1bdda1838b342c4b73558656af9a39d70f2015ec))
* **substrate:** attribute observations and record the cost baseline ([#708](https://github.com/inkatze/planwright/issues/708)) ([19d373e](https://github.com/inkatze/planwright/commit/19d373ed310dbc28abd2cd62aefb85d429ba8a5c))
* **tower:** enforce the tower deny floor from the plugin in sessions marked as towers ([#690](https://github.com/inkatze/planwright/issues/690)) ([080016d](https://github.com/inkatze/planwright/commit/080016dd4bc83155e8fcb995567396facff54fac))
* **tower:** placement classifier and the tower_placement knob ([#684](https://github.com/inkatze/planwright/issues/684)) ([9183809](https://github.com/inkatze/planwright/commit/9183809187a0d4d6f9f1b66207b98ffa51a4645a))
* **tower:** run the tower profile's hooks under --settings ([#680](https://github.com/inkatze/planwright/issues/680)) ([8d7b477](https://github.com/inkatze/planwright/commit/8d7b477595e65306de74f9ac48ac28fe1f90f089))
* **worker-guard:** admit argument-independent command substitution ([#675](https://github.com/inkatze/planwright/issues/675)) ([4bbf663](https://github.com/inkatze/planwright/commit/4bbf663f1f3f18860f720b09e9721d088d1b3d5f))
* **worker-guard:** self-approval policy, deny-block floor, and the own-branch arm ([#691](https://github.com/inkatze/planwright/issues/691)) ([3f10374](https://github.com/inkatze/planwright/commit/3f103743b573a3becb8154fef53d5ff794ed5a2b))


### Bug Fixes

* **bounded-run:** stop a watcher sleep from outliving its runner ([#712](https://github.com/inkatze/planwright/issues/712)) ([9fb58d0](https://github.com/inkatze/planwright/commit/9fb58d0806f94de14f5b7b12e0cec0e5e4cd4953))

## [0.61.0](https://github.com/inkatze/planwright/compare/v0.60.0...v0.61.0) (2026-10-17)


### Features

* **fleet-messaging:** add the messaging enforcement point and its drift guard ([#669](https://github.com/inkatze/planwright/issues/669)) ([ecda028](https://github.com/inkatze/planwright/commit/ecda028bd3431ad5e41316b6c7ffda686fbad63d))
* **flight:** fire every in-run point on a visual flight ([#671](https://github.com/inkatze/planwright/issues/671)) ([38430e5](https://github.com/inkatze/planwright/commit/38430e53e75c446331b0df10c3eefc6b8c05163c))
* **inception:** add the /inception skill walking skeleton ([#673](https://github.com/inkatze/planwright/issues/673)) ([bf9a27b](https://github.com/inkatze/planwright/commit/bf9a27b70768e49d5de773f3e2f7746348bf6bce))
* **inception:** add the discipline-card format, authoring recipe, and product-strategy card ([#661](https://github.com/inkatze/planwright/issues/661)) ([6666c77](https://github.com/inkatze/planwright/commit/6666c77535ba80ffcc3b08cfe2ef8949af362ed0))
* **inception:** render dashboard and pitch exports with an offered publish step ([#670](https://github.com/inkatze/planwright/issues/670)) ([fcd257a](https://github.com/inkatze/planwright/commit/fcd257a722f27faa14a13ee54b52a7d3daf6ed46))
* **merge-policy:** add the policy-class merge evaluator and helper ([#667](https://github.com/inkatze/planwright/issues/667)) ([b571419](https://github.com/inkatze/planwright/commit/b5714190e264089be5d337f4e06a366a09113712))
* **ready-guard:** make the behind-base refusal configurable ([#650](https://github.com/inkatze/planwright/issues/650)) ([5be89a5](https://github.com/inkatze/planwright/commit/5be89a5826ecc16c96118bec5a1112312d8d5a58))
* **review:** add the review backtest corpus, replay harness, and cost metric ([#666](https://github.com/inkatze/planwright/issues/666)) ([06a3084](https://github.com/inkatze/planwright/commit/06a3084caa116024f28ba605a297a4ae44d8268e))
* **step-record:** records, fingerprints, reuse lookup, and limited in the status ([#663](https://github.com/inkatze/planwright/issues/663)) ([02e2447](https://github.com/inkatze/planwright/commit/02e24479ce1131ed35fdf265bdcd4e558771dd33))
* **tower-guard:** ask for every name the force-push helper goes by ([#668](https://github.com/inkatze/planwright/issues/668)) ([7b596f6](https://github.com/inkatze/planwright/commit/7b596f68c4e20f32a9f20cef5cd49fb6f0e84e91))
* **tower:** an operator-requested force-push path and purge preparation ([#665](https://github.com/inkatze/planwright/issues/665)) ([914a57f](https://github.com/inkatze/planwright/commit/914a57f816e0e414951b1999f9bc626e9647708c))


### Bug Fixes

* **flight-record:** land the record renderer's held security fixes ([#662](https://github.com/inkatze/planwright/issues/662)) ([dbcb0d8](https://github.com/inkatze/planwright/commit/dbcb0d8f851f993e20d7fdb7a32acb93a9a4f9ac))

## [0.60.0](https://github.com/inkatze/planwright/compare/v0.59.0...v0.60.0) (2026-10-12)


### Features

* **ci:** parse every shell file under bash 3.2 and lint its misparses ([#651](https://github.com/inkatze/planwright/issues/651)) ([c71b102](https://github.com/inkatze/planwright/commit/c71b1022490e35d8f699f4cb404d66efce72d691))
* **custom-steps:** resolver admits the expensive-check and quota-handling step fields ([#656](https://github.com/inkatze/planwright/issues/656)) ([d6d305c](https://github.com/inkatze/planwright/commit/d6d305c11f39f469a6dd1f3ba38b24d38473057b))
* **doctrine:** accept green CI on a pushed head as Agent-resolvable proof ([#653](https://github.com/inkatze/planwright/issues/653)) ([c9d74ea](https://github.com/inkatze/planwright/commit/c9d74ea56ce909d86292a725e000d997b3ab2a21))
* **quota:** read Claude clearance evidence from worker rate-limit frames ([#659](https://github.com/inkatze/planwright/issues/659)) ([1f201fa](https://github.com/inkatze/planwright/commit/1f201fa4060805ade2f9f52091f2f4142d6da009))
* **skills:** authoring skills follow the spec root's posture ([#657](https://github.com/inkatze/planwright/issues/657)) ([44255d0](https://github.com/inkatze/planwright/commit/44255d0c4c289f45c83c8a45eb2720e558dc0440))
* **substrate:** derive the script layer's tier partition from the call graph ([#658](https://github.com/inkatze/planwright/issues/658)) ([e61d526](https://github.com/inkatze/planwright/commit/e61d526243b83b62353c35e04e34e207901533a9))
* **sync:** apply the base-merge policy and a resolve mode to the base sync ([#655](https://github.com/inkatze/planwright/issues/655)) ([abe5f97](https://github.com/inkatze/planwright/commit/abe5f978ef0b7c62e2dfa3d0982d4ad4b3551d7e))

## [0.59.0](https://github.com/inkatze/planwright/compare/v0.58.0...v0.59.0) (2026-10-11)


### Features

* **doctrine:** add the messaging-transport doctrine and its knobs ([#648](https://github.com/inkatze/planwright/issues/648)) ([e3d4ef8](https://github.com/inkatze/planwright/commit/e3d4ef8424b9af53d6c0af3cbf4b65ac786f4b22))
* **quota:** add the per-vendor hold store and usage ledger ([#647](https://github.com/inkatze/planwright/issues/647)) ([a588589](https://github.com/inkatze/planwright/commit/a58858983017e7516e88f2107f3eae60d300787f))
* **step-record:** default --head and --end so workers need no substitution ([#640](https://github.com/inkatze/planwright/issues/640)) ([94de3eb](https://github.com/inkatze/planwright/commit/94de3eba458ec346d50f2ba40172b250f2a8dea1))
* **worker-guard:** close the zsh model and other-process environment gaps ([#645](https://github.com/inkatze/planwright/issues/645)) ([ff50687](https://github.com/inkatze/planwright/commit/ff50687f6c76152d6ef1175ce8fea13907e782e0))
* **worker-guard:** read segments in run order, model cd and plain assignments ([#637](https://github.com/inkatze/planwright/issues/637)) ([1d5421b](https://github.com/inkatze/planwright/commit/1d5421bf5562abd5a4d8cc0f8c25e24ad9acb7ad))


### Bug Fixes

* **quota:** let a higher layer override a conflicting vendors catalog entry ([#638](https://github.com/inkatze/planwright/issues/638)) ([c834946](https://github.com/inkatze/planwright/commit/c8349467b614ea3e736dadd536cdc6f1e15d355b))


### Performance Improvements

* cut config-read process spawns so the test suite fits its time budget ([#644](https://github.com/inkatze/planwright/issues/644)) ([898bb06](https://github.com/inkatze/planwright/commit/898bb06ccbe5c36107fc5ae9c67695d713266f49))

## [0.58.0](https://github.com/inkatze/planwright/compare/v0.57.0...v0.58.0) (2026-10-09)


### Features

* **execute-task:** hold a full_suite_pool slot for every full-suite attempt ([#630](https://github.com/inkatze/planwright/issues/630)) ([68025a8](https://github.com/inkatze/planwright/commit/68025a88937aef8588423b31337d4a6336f957cc))
* **locks:** release the fleet lock by owner token in its remaining consumers ([#635](https://github.com/inkatze/planwright/issues/635)) ([623a1d0](https://github.com/inkatze/planwright/commit/623a1d0b83ef778fd3ffe9cb120d5ec3cf5bc496))


### Performance Improvements

* **test-runner:** start the slowest test files first so the suite has no long tail ([#631](https://github.com/inkatze/planwright/issues/631)) ([7b55818](https://github.com/inkatze/planwright/commit/7b558183e6d9c189cb6f8736878252891301fc8d))

## [0.57.0](https://github.com/inkatze/planwright/compare/v0.56.0...v0.57.0) (2026-10-09)


### Features

* **locks:** adopt the lock holders onto the shared lock primitive ([#603](https://github.com/inkatze/planwright/issues/603)) ([c52b802](https://github.com/inkatze/planwright/commit/c52b80233d2c57692c66976dc0d057f3fbf99cbb))
* **relay:** message listed peers directly; make the pane relay refuse and confirm ([#626](https://github.com/inkatze/planwright/issues/626)) ([9a0b858](https://github.com/inkatze/planwright/commit/9a0b858b881d1d7ea1c0f21eab96819eaa132462))

## [0.56.0](https://github.com/inkatze/planwright/compare/v0.55.0...v0.56.0) (2026-10-08)


### Features

* **quota:** add the vendors catalog, its resolver, and the limit classifier ([#617](https://github.com/inkatze/planwright/issues/617)) ([3b9396e](https://github.com/inkatze/planwright/commit/3b9396e1a80cc4b95d0eca0f131f4561a7d6baf8))
* **spec-location:** run execution against a spec root outside the work repository ([#616](https://github.com/inkatze/planwright/issues/616)) ([8fc3140](https://github.com/inkatze/planwright/commit/8fc3140fb9c4591af2fc4a10a352a17f85dd146a))
* **spec:** tower-placement kickoff sign-off ([#619](https://github.com/inkatze/planwright/issues/619)) ([c813704](https://github.com/inkatze/planwright/commit/c81370400c99506abc718af8fee36b5e1f90e6bb))
* **tower:** extend the tower posture for the front door ([#601](https://github.com/inkatze/planwright/issues/601)) ([df70b7a](https://github.com/inkatze/planwright/commit/df70b7a64ae1a37691ae470c7be4905c65500194))


### Bug Fixes

* **fleet:** clear stale attention rows a dead earlier tower left behind ([#615](https://github.com/inkatze/planwright/issues/615)) ([b465813](https://github.com/inkatze/planwright/commit/b465813b2dea7288935f84615abfc3319bb6629c))
* **guards:** defer more shell expansion and quoting forms ([#618](https://github.com/inkatze/planwright/issues/618)) ([2a51986](https://github.com/inkatze/planwright/commit/2a519861d29b8960ae41a7f424e33a4366395911))

## [0.55.0](https://github.com/inkatze/planwright/compare/v0.54.0...v0.55.0) (2026-10-08)


### Features

* **custom-steps:** add the step pool helper and its config knobs ([#610](https://github.com/inkatze/planwright/issues/610)) ([307c9e0](https://github.com/inkatze/planwright/commit/307c9e05c79d1dddececdc71e2d9d2124f90f7ce))
* **guards:** print echoed expansions with printf and guard the sanitizer source ([#606](https://github.com/inkatze/planwright/issues/606)) ([5f732e8](https://github.com/inkatze/planwright/commit/5f732e87bfa26ead87f9c3573358a574c06aa936))
* **orchestrate:** run the meta-tower's dispatch step in its own session ([#604](https://github.com/inkatze/planwright/issues/604)) ([7cf02aa](https://github.com/inkatze/planwright/commit/7cf02aa6b4ececc795d64886a0b90f677dff4603))
* **spec-location:** name a spec by its bare identifier on every identity seam ([#598](https://github.com/inkatze/planwright/issues/598)) ([49d79cb](https://github.com/inkatze/planwright/commit/49d79cb566c7fba55f6dcd5d58a1c76ba7397fa0))


### Bug Fixes

* **echo-discipline:** restore main's red echo-discipline check by guarding step-pool's helper source ([#612](https://github.com/inkatze/planwright/issues/612)) ([c4ccd98](https://github.com/inkatze/planwright/commit/c4ccd981e9aa03bacace8e93baa49110aaac7af5))
* **guards:** the guards now defer commands containing a shell comment ([#609](https://github.com/inkatze/planwright/issues/609)) ([5b7933b](https://github.com/inkatze/planwright/commit/5b7933b6939cd09efd941e131843d43867b69776))
* **lock-lib:** read a dead lock owner as dead whatever the caller path contains ([#597](https://github.com/inkatze/planwright/issues/597)) ([f0d17a0](https://github.com/inkatze/planwright/commit/f0d17a05052529ae49ab06fa6fb09dea6b7e7e77))
* **streamjson:** report a pending request over an earlier turn's result ([#602](https://github.com/inkatze/planwright/issues/602)) ([2bd4a88](https://github.com/inkatze/planwright/commit/2bd4a882f73a9ce6ac85390801dd386a35e147cb))
* **tests:** keep fleet test suites out of the operator's real fleet registry ([#608](https://github.com/inkatze/planwright/issues/608)) ([9ea089a](https://github.com/inkatze/planwright/commit/9ea089a8abac363e8b34229c97343c63e5620e94))

## [0.54.0](https://github.com/inkatze/planwright/compare/v0.53.0...v0.54.0) (2026-10-06)


### Features

* **check:** describe the detached tmux launch and guard against the old shape ([#589](https://github.com/inkatze/planwright/issues/589)) ([2120b87](https://github.com/inkatze/planwright/commit/2120b87d941034dd825a8bfa85d4532ca81091e7))
* **dispatch:** confirm a tmux worker's startup from its SessionStart hook ([#590](https://github.com/inkatze/planwright/issues/590)) ([5afd9ab](https://github.com/inkatze/planwright/commit/5afd9ab800388404f3ee9afc8c01c55ca5d71530))
* **spec:** quota-handling kickoff sign-off ([#587](https://github.com/inkatze/planwright/issues/587)) ([4001194](https://github.com/inkatze/planwright/commit/40011943fececb61b20a62dd25c4345157fee4de))


### Bug Fixes

* **guard:** defer unexpanded operands and -v forms in both command guards ([#592](https://github.com/inkatze/planwright/issues/592)) ([13b5de0](https://github.com/inkatze/planwright/commit/13b5de0a33acade0a1a452ec84ec3b957036116e))
* **resolve-root:** name core.bare and its repair when a working tree is marked bare ([#586](https://github.com/inkatze/planwright/issues/586)) ([441cdb7](https://github.com/inkatze/planwright/commit/441cdb711c0da1a7efbe7e50e951c10334091fd6))

## [0.53.0](https://github.com/inkatze/planwright/compare/v0.52.0...v0.53.0) (2026-10-05)


### Features

* **tower:** flight lifecycle pushes and the crash policy for flight workers ([#579](https://github.com/inkatze/planwright/issues/579)) ([36e1daa](https://github.com/inkatze/planwright/commit/36e1daa320032b93898c94a45568dc18a310ff0f))

## [0.52.0](https://github.com/inkatze/planwright/compare/v0.51.0...v0.52.0) (2026-10-05)


### Features

* **dispatch:** launch the tmux worker detached, with its safety arms ([#581](https://github.com/inkatze/planwright/issues/581)) ([7fd70ee](https://github.com/inkatze/planwright/commit/7fd70ee448783d3f8a95a4e5fab222fdca123960))
* **spec:** worker-permission-ergonomics extension kickoff sign-off ([#582](https://github.com/inkatze/planwright/issues/582)) ([81fe6eb](https://github.com/inkatze/planwright/commit/81fe6eb423eb4ea43a5ecf9f093845b4b2e09b80))


### Bug Fixes

* **orchestrate:** count dispatch markers across worktrees of a repository ([#576](https://github.com/inkatze/planwright/issues/576)) ([db3fff7](https://github.com/inkatze/planwright/commit/db3fff78e4ca701bdb170b5aa6b1454ef150a752))
* **relay:** stage the tmux relay paste unterminated so one Enter submits it ([#571](https://github.com/inkatze/planwright/issues/571)) ([e933587](https://github.com/inkatze/planwright/commit/e9335871f2c4596538264e6b9b7e771282c3604a))
* **scripts:** restore the executable bit on ready-flip.sh and guard script modes ([#577](https://github.com/inkatze/planwright/issues/577)) ([2a3c028](https://github.com/inkatze/planwright/commit/2a3c028032b2f5175db1b2b8613edbccc4f68c46))

## [0.51.0](https://github.com/inkatze/planwright/compare/v0.50.0...v0.51.0) (2026-10-04)


### Features

* **human-gates:** add the ready-flip helper and its wiring ([#557](https://github.com/inkatze/planwright/issues/557)) ([732a63a](https://github.com/inkatze/planwright/commit/732a63a7cfa122337440db2d5b49fd7bc109a19b))


### Bug Fixes

* **custom-steps:** resolve every point in one pass so the guard fits its deadline ([#561](https://github.com/inkatze/planwright/issues/561)) ([783c2ac](https://github.com/inkatze/planwright/commit/783c2ac6b24448ea53d40d970bd23a4562e59ae8))
* **orchestrate-state:** hold a task whose remote branch carries unmerged work ([#569](https://github.com/inkatze/planwright/issues/569)) ([a29b4f1](https://github.com/inkatze/planwright/commit/a29b4f1ca710392dcb91f68edd26aa65b3502929))
* **ready-flip:** address the cubic findings on the ready-flip helper ([#565](https://github.com/inkatze/planwright/issues/565)) ([c49d28d](https://github.com/inkatze/planwright/commit/c49d28d6a1403414e888bd7615c186191369e552))
* **skills:** issue one plain command per Bash call in dispatched runs ([#568](https://github.com/inkatze/planwright/issues/568)) ([df191ae](https://github.com/inkatze/planwright/commit/df191ae839cf7d6da7fedd80006910a161b7d55b))
* **step-record:** take run ids and records under lock-lib ([#563](https://github.com/inkatze/planwright/issues/563)) ([52326ef](https://github.com/inkatze/planwright/commit/52326ef14de49dd39205478664109c98bdf4c32a))
* **tests:** make the permission-matcher test parse under bash 3.2 ([#567](https://github.com/inkatze/planwright/issues/567)) ([8b38f4a](https://github.com/inkatze/planwright/commit/8b38f4a7e6e2b00b5681cc381c534699f9804562))

## [0.50.0](https://github.com/inkatze/planwright/compare/v0.49.0...v0.50.0) (2026-10-02)


### Features

* **fleet:** deliberate-wedge lifecycle rehearsal ([#553](https://github.com/inkatze/planwright/issues/553)) ([6edf026](https://github.com/inkatze/planwright/commit/6edf0260bb749377d10f291d1ddaaa41feeeffc9))
* **fleet:** dispatch-record reconcile and multi-tower adversarial suite ([#550](https://github.com/inkatze/planwright/issues/550)) ([a885467](https://github.com/inkatze/planwright/commit/a88546746a2279d8fa1328d74dfcbc789d72a341))
* **guards:** add the policy guard and the profile floor ([#549](https://github.com/inkatze/planwright/issues/549)) ([af2690c](https://github.com/inkatze/planwright/commit/af2690c9044dd271c3e814d3deb8a78c68aac5d6))
* **skills:** sign-off prose in the gate-wired skills ([#552](https://github.com/inkatze/planwright/issues/552)) ([fffadbe](https://github.com/inkatze/planwright/commit/fffadbe15627ce0be526474e6a85c198f0a8e66f))
* **spec-location:** migrate the script callers onto the resolved spec root ([#548](https://github.com/inkatze/planwright/issues/548)) ([dee2dea](https://github.com/inkatze/planwright/commit/dee2dea6add7603d1436323c4e40553efec5bba1))
* **tower:** shared flight sweep and its derived index (tower-front-door task 7) ([#539](https://github.com/inkatze/planwright/issues/539)) ([cb58e33](https://github.com/inkatze/planwright/commit/cb58e3392d49284ed3bdcc6d09aa6ff6fc8c3e3c))
* **worker-guard:** approve declared command step lines ([#551](https://github.com/inkatze/planwright/issues/551)) ([be85b5e](https://github.com/inkatze/planwright/commit/be85b5e281300cf4695e1f2463af1d530385da9e))


### Bug Fixes

* **scripts:** make check-no-ci-evals and tower-queue parse under bash 3.2 ([#556](https://github.com/inkatze/planwright/issues/556)) ([90e3b4b](https://github.com/inkatze/planwright/commit/90e3b4bed821e1456d5d1c41bcbdbbf4c203d0f9))

## [0.49.0](https://github.com/inkatze/planwright/compare/v0.48.0...v0.49.0) (2026-09-30)


### ⚠ BREAKING CHANGES

* **config:** ready_flip_policy ships as unit-owner, so task PRs will be marked ready by the executing skill instead of waiting for a person once the ready-flip helper lands; set ready_flip_policy: human to keep the old behaviour.
* **custom-steps:** the review_sequence config key is removed; rename it to steps_convergence in every layer that sets it.

### Features

* **config:** declare the human-gate policy knobs ([#525](https://github.com/inkatze/planwright/issues/525)) ([a5d5a96](https://github.com/inkatze/planwright/commit/a5d5a965636d51da77e425b6c5ecf1a2e40c68c4))
* **custom-steps:** add step records and the PR-body fold ([#531](https://github.com/inkatze/planwright/issues/531)) ([f9808e5](https://github.com/inkatze/planwright/commit/f9808e527ce1d6bf29a0b3116080253cc94b109b))
* **execute-task:** wire the unit points into /execute-task ([#535](https://github.com/inkatze/planwright/issues/535)) ([ad501ac](https://github.com/inkatze/planwright/commit/ad501ac733ed965a89f76b84e46394312f5bec53))
* **fleet-streamjson:** add a read-only pending verb so a tower can see what a worker is asking ([#538](https://github.com/inkatze/planwright/issues/538)) ([72d10d8](https://github.com/inkatze/planwright/commit/72d10d8fb50311f9e164e34e6f8137ee4a63e7c3))
* **fleet:** check every frame before it reaches a worker's stdin ([#516](https://github.com/inkatze/planwright/issues/516)) ([0700751](https://github.com/inkatze/planwright/commit/07007515d7d170be00a33fce888c8194abbcaa83))
* **fleet:** reap a leaked worker process with fleet-cleanup.sh process ([#523](https://github.com/inkatze/planwright/issues/523)) ([c9c3787](https://github.com/inkatze/planwright/commit/c9c37871e6888ed80f1116f3459e5b03aeb66fb7))
* **fleet:** run the periodic sweep on a schedule with an observing reap ([#536](https://github.com/inkatze/planwright/issues/536)) ([56a353e](https://github.com/inkatze/planwright/commit/56a353ed69bebbb2419b8d362c4572bda3e860ea))
* **resolve-root:** add the spec kind with a configurable spec root ([#521](https://github.com/inkatze/planwright/issues/521)) ([821fb2f](https://github.com/inkatze/planwright/commit/821fb2f8d063646e5b26d123da91fb576918b954))
* **sign-off:** record sign-offs in trailers and rebuild the checklist from them ([#530](https://github.com/inkatze/planwright/issues/530)) ([dca8ae4](https://github.com/inkatze/planwright/commit/dca8ae44f3a84d1131a6f0ff7fdcfc0c930fbda0))
* **spec-location:** converge the root chain and overlay layers on the resolver ([#533](https://github.com/inkatze/planwright/issues/533)) ([47667c9](https://github.com/inkatze/planwright/commit/47667c946a071965e27b61087620be1ee75548e5))
* **spec-location:** golden fixture and literal-path guard ([#528](https://github.com/inkatze/planwright/issues/528)) ([a2c0046](https://github.com/inkatze/planwright/commit/a2c004616657f064a734af9be0335f22f578918d))
* **spec:** test-throughput kickoff sign-off ([#522](https://github.com/inkatze/planwright/issues/522)) ([a9b1be5](https://github.com/inkatze/planwright/commit/a9b1be577c6a1a3bae9eb51556b2b2459f091203))
* **test-runner:** share one machine-wide ticket pool across test runs ([#537](https://github.com/inkatze/planwright/issues/537)) ([75c941a](https://github.com/inkatze/planwright/commit/75c941a03a3a4046bdd43bca0acc99bf7c983714))
* **tower:** render and land the visual-flight audit record ([#527](https://github.com/inkatze/planwright/issues/527)) ([2d71e5b](https://github.com/inkatze/planwright/commit/2d71e5b7f62fc457516b2dae2147f26e3a0d0df1))
* **tower:** routing behavioral eval fixtures and the eval-only seam ([#534](https://github.com/inkatze/planwright/issues/534)) ([4e07441](https://github.com/inkatze/planwright/commit/4e07441d83c0615850f12453e8b14d340636002e))


### Bug Fixes

* **guard-wiring:** ignore comment mentions and resolve every mise edge form ([#514](https://github.com/inkatze/planwright/issues/514)) ([12bcc88](https://github.com/inkatze/planwright/commit/12bcc8825d717f1c92a50d20df165fe41658c469))
* **secrets:** allowlist the fleet-cleanup strand-key test fixture ([#526](https://github.com/inkatze/planwright/issues/526)) ([b9a217f](https://github.com/inkatze/planwright/commit/b9a217fb643247f1b975e7edeb59f7858c450a51))
* **spec-location:** rebase the golden fixture on the retired review-sequence knob ([#532](https://github.com/inkatze/planwright/issues/532)) ([4745163](https://github.com/inkatze/planwright/commit/47451636e3e65f4c19efdeb44296ff782263affb))


### Code Refactoring

* **custom-steps:** retire the review-sequence knob; flights run skill steps only ([#524](https://github.com/inkatze/planwright/issues/524)) ([c4a9a83](https://github.com/inkatze/planwright/commit/c4a9a839ac2f6d9e97fb9fa811b3e6b18b0528c5))

## [0.48.0](https://github.com/inkatze/planwright/compare/v0.47.0...v0.48.0) (2026-09-28)


### Features

* **resolve-root:** add an install and repo root resolver ([#510](https://github.com/inkatze/planwright/issues/510)) ([5b83fd4](https://github.com/inkatze/planwright/commit/5b83fd43781f6918c8f8eb6c3cd6948ea359fea6))
* **tower:** dispatch visual flights through /offload to their own worktree ([#511](https://github.com/inkatze/planwright/issues/511)) ([ac21250](https://github.com/inkatze/planwright/commit/ac21250cabb809f77ab70fec6ad288ea8cf79c2b))

## [0.47.0](https://github.com/inkatze/planwright/compare/v0.46.0...v0.47.0) (2026-09-28)


### Features

* **custom-steps:** the steps catalog, the point keys, and the resolver ([#509](https://github.com/inkatze/planwright/issues/509)) ([c63a548](https://github.com/inkatze/planwright/commit/c63a548a4dd2c551de265e4f0c9553a22651e239))


### Bug Fixes

* **scripts:** pass multi-line awk values through ENVIRON ([#508](https://github.com/inkatze/planwright/issues/508)) ([8e4197c](https://github.com/inkatze/planwright/commit/8e4197c8271161c0de13b0ea680fc1868da98cdd))
* **tower:** close the core's security-zone findings ([#512](https://github.com/inkatze/planwright/issues/512)) ([94163a7](https://github.com/inkatze/planwright/commit/94163a76324bcd3843995fac7074423691c1942b))

## [0.46.0](https://github.com/inkatze/planwright/compare/v0.45.0...v0.46.0) (2026-09-25)


### Features

* **guard-coverage:** guard-catalog entries and the registration sweep ([#499](https://github.com/inkatze/planwright/issues/499)) ([db08364](https://github.com/inkatze/planwright/commit/db083647d57eab965ac60fb9fa9c7c2486d2f93a))
* **spec-format:** flight branch and worktree grammar ([#503](https://github.com/inkatze/planwright/issues/503)) ([840bb1c](https://github.com/inkatze/planwright/commit/840bb1ceb1a14a028472dfedf789662e1560595b))
* **spec:** review-effectiveness kickoff sign-off ([#507](https://github.com/inkatze/planwright/issues/507)) ([9fa766f](https://github.com/inkatze/planwright/commit/9fa766fba2e20faa02872c815289e3cfa83af7f9))
* **tower:** the /tower skill core ([#502](https://github.com/inkatze/planwright/issues/502)) ([4a93f21](https://github.com/inkatze/planwright/commit/4a93f21bf62e694ef7cf9464e95a0d1d5ea095af))


### Bug Fixes

* **execute-task:** keep the repo's core.sshCommand in the convergence sync fetch ([#498](https://github.com/inkatze/planwright/issues/498)) ([1016c13](https://github.com/inkatze/planwright/commit/1016c135cab23bc664ba624ae237a1f0ea514ce3))
* **guard-wiring:** stop counting wait_for as a reachability edge ([#504](https://github.com/inkatze/planwright/issues/504)) ([7d031c0](https://github.com/inkatze/planwright/commit/7d031c0185d33a2822c3a97c0dfa8a92b81d26ca))

## [0.45.0](https://github.com/inkatze/planwright/compare/v0.44.0...v0.45.0) (2026-09-24)


### Features

* **operator-dialogue:** instantiate the disciplines at /orchestrate, /resume and /drain ([#492](https://github.com/inkatze/planwright/issues/492)) ([59c8ee4](https://github.com/inkatze/planwright/commit/59c8ee4422a4bbbbf8330f9f0640c86a34b58696))
* **operator-dialogue:** turn-shape eval invariants and sidedness check ([#489](https://github.com/inkatze/planwright/issues/489)) ([297cdc4](https://github.com/inkatze/planwright/commit/297cdc4640cf77cca9c8b7521afa1990eb3dfd99))

## [0.44.0](https://github.com/inkatze/planwright/compare/v0.43.0...v0.44.0) (2026-09-23)


### Features

* **spec:** custom-spec-location kickoff sign-off ([#487](https://github.com/inkatze/planwright/issues/487)) ([3242426](https://github.com/inkatze/planwright/commit/32424263307c518ebb03e878c4027b29348f09f1))
* **spec:** custom-steps kickoff sign-off ([#488](https://github.com/inkatze/planwright/issues/488)) ([8c2c90a](https://github.com/inkatze/planwright/commit/8c2c90a33c42fa4a3e8c4e0b1a0597861292cdf5))
* **spec:** human-gates kickoff sign-off ([#490](https://github.com/inkatze/planwright/issues/490)) ([d1fba9f](https://github.com/inkatze/planwright/commit/d1fba9f4cdc6b7f8e3b616f7d3938ed4bb3f56a3))
* **tower-comms:** route the tower loop's turns through the operator queue ([#486](https://github.com/inkatze/planwright/issues/486)) ([ada82fd](https://github.com/inkatze/planwright/commit/ada82fd20dee2bb7e6a5717643bd92b4a1b2352a))


### Bug Fixes

* **tower-reply-hook:** verify the fleet home, and claim only what the marker stamp guarantees ([#477](https://github.com/inkatze/planwright/issues/477)) ([f41dc06](https://github.com/inkatze/planwright/commit/f41dc0625f2e941cdd93841b851802b1ac7a0002))

## [0.43.0](https://github.com/inkatze/planwright/compare/v0.42.1...v0.43.0) (2026-09-19)


### Features

* **tower-comms:** capture the operator's asks and answer prompts from their written rules ([#475](https://github.com/inkatze/planwright/issues/475)) ([5b78e33](https://github.com/inkatze/planwright/commit/5b78e333a40678606cffd022f84ace2274675a88))
* **tower-comms:** log replies, ticks and delivered turns from the tower (task 2) ([#468](https://github.com/inkatze/planwright/issues/468)) ([687163d](https://github.com/inkatze/planwright/commit/687163db78aa48d15b01f9e0c0ab5bc6b2223c0e))
* **tower-queue:** add the queue store and its verbs ([#467](https://github.com/inkatze/planwright/issues/467)) ([a8011b2](https://github.com/inkatze/planwright/commit/a8011b253ce3d32e0a30cf2370a2da75b6dc5cc5))
* **tower-queue:** deliver the knock, detect away, and push once per departure ([#474](https://github.com/inkatze/planwright/issues/474)) ([e362c0c](https://github.com/inkatze/planwright/commit/e362c0cf512adfdc991d6c3d413ccbca49c06aeb))
* **tower-queue:** settle items on evidence, merge duplicates, catch up ([#471](https://github.com/inkatze/planwright/issues/471)) ([cdcc802](https://github.com/inkatze/planwright/commit/cdcc802b23e613bd800b4afc1b275ca32dc19702))


### Bug Fixes

* **tower-queue:** stop the field guard refusing multi-byte text ([#472](https://github.com/inkatze/planwright/issues/472)) ([f9af67c](https://github.com/inkatze/planwright/commit/f9af67c308a64e4e92f4bb17c97457f246a15344))

## [0.42.1](https://github.com/inkatze/planwright/compare/v0.42.0...v0.42.1) (2026-09-15)


### Bug Fixes

* **guard:** stop deferring read-only commands that stall dispatched workers ([#463](https://github.com/inkatze/planwright/issues/463)) ([5770004](https://github.com/inkatze/planwright/commit/577000493b5ba0e46cc46ca4248341e63f2eb541))

## [0.42.0](https://github.com/inkatze/planwright/compare/v0.41.1...v0.42.0) (2026-09-14)


### Features

* **locks:** one atomic-create advisory lock for the script layer ([#458](https://github.com/inkatze/planwright/issues/458)) ([69c8371](https://github.com/inkatze/planwright/commit/69c8371abb3e92dd0b03c85b46b53b326e1991b3))


### Bug Fixes

* **locks:** stop clearing a working path that a sibling has already moved onto ([#462](https://github.com/inkatze/planwright/issues/462)) ([1e873e5](https://github.com/inkatze/planwright/commit/1e873e592137e9d91922dc85bafbcf7c25dd0a8f))

## [0.41.1](https://github.com/inkatze/planwright/compare/v0.41.0...v0.41.1) (2026-09-13)


### Bug Fixes

* **observations:** sign the carry commit, and stop tracking relay scratch ([#455](https://github.com/inkatze/planwright/issues/455)) ([a0d312b](https://github.com/inkatze/planwright/commit/a0d312b7fa114c51541e1ea29a077eb27b044008))

## [0.41.0](https://github.com/inkatze/planwright/compare/v0.40.0...v0.41.0) (2026-09-13)


### Features

* **doctrine:** add the tower conversation rule doc and its budget raise ([#445](https://github.com/inkatze/planwright/issues/445)) ([4c37bdc](https://github.com/inkatze/planwright/commit/4c37bdc85246c80bacb1bbc618f58085d0dd3ce2))
* **tower-comms:** ship the event log and the scorecard (task 1) ([#451](https://github.com/inkatze/planwright/issues/451)) ([e8b1bbf](https://github.com/inkatze/planwright/commit/e8b1bbf7b610ee19edc7601798cdc21546cc4411))


### Bug Fixes

* **fleet:** approve a worker's opening plugin-script call, and say when it cannot ([#443](https://github.com/inkatze/planwright/issues/443)) ([59dc820](https://github.com/inkatze/planwright/commit/59dc8208c04b922e24506c1c565dab64c0569ee3))
* **fleet:** report the stall class honestly at the dispatch and relay layers ([#444](https://github.com/inkatze/planwright/issues/444)) ([cfe3065](https://github.com/inkatze/planwright/commit/cfe30650a36d1d593f0da519ed326df0062e7af5))
* **guards:** stop one branch's fixture from reddening every sibling's gate ([#453](https://github.com/inkatze/planwright/issues/453)) ([fc36d67](https://github.com/inkatze/planwright/commit/fc36d67b489253e4187c516fab5eb6db0eb45824))

## [0.40.0](https://github.com/inkatze/planwright/compare/v0.39.0...v0.40.0) (2026-09-12)


### Features

* **guards:** hold a budget exception to the margin it was granted at ([#439](https://github.com/inkatze/planwright/issues/439)) ([e7501d7](https://github.com/inkatze/planwright/commit/e7501d7d129e21e5df15490777b04f6f9993ba43))
* **guards:** say why a budget exception went inert, not just that it did ([#432](https://github.com/inkatze/planwright/issues/432)) ([7845727](https://github.com/inkatze/planwright/commit/784572778a1e8d15083458564fd3727ad098fdbc))
* **spec:** tower-comms kickoff sign-off ([#437](https://github.com/inkatze/planwright/issues/437)) ([d10eb82](https://github.com/inkatze/planwright/commit/d10eb82232317d0fa92a086d01d68af5d5a23122))
* **spec:** universal-binary kickoff sign-off ([#436](https://github.com/inkatze/planwright/issues/436)) ([bd0ab0c](https://github.com/inkatze/planwright/commit/bd0ab0c777a4258d30457cf62b1217cab4032098))


### Bug Fixes

* **dispatch:** let a dispatched worker actually do routine work ([#441](https://github.com/inkatze/planwright/issues/441)) ([17d919b](https://github.com/inkatze/planwright/commit/17d919be6557e3d2dd5d81ae69d61dd3f3e78168))
* **fleet:** write the queue row under the lock that guards what it reflects ([#438](https://github.com/inkatze/planwright/issues/438)) ([85af215](https://github.com/inkatze/planwright/commit/85af215d1de000fa124ce424cf0282afff3a14da))

## [0.39.0](https://github.com/inkatze/planwright/compare/v0.38.0...v0.39.0) (2026-09-08)


### Features

* **guards:** gate the test suite's wall-clock against committed budgets ([#403](https://github.com/inkatze/planwright/issues/403)) ([c75f006](https://github.com/inkatze/planwright/commit/c75f006de418a22b7509a8828277ac6ee22854a0))
* **validator:** doctrine-grounded hardening rules (format-grammar task 3) ([#401](https://github.com/inkatze/planwright/issues/401)) ([d866e67](https://github.com/inkatze/planwright/commit/d866e6799c8ea898815923ca839fa00345273b40))


### Bug Fixes

* **fleet:** give the fleet lock a primitive that actually excludes ([#409](https://github.com/inkatze/planwright/issues/409)) ([2dc5363](https://github.com/inkatze/planwright/commit/2dc53636a536a244a212502180c8974cf0c264dd))

## [0.38.0](https://github.com/inkatze/planwright/compare/v0.37.0...v0.38.0) (2026-09-08)


### Features

* **allocation:** state the model roster once and keep the top escalation-only ([#422](https://github.com/inkatze/planwright/issues/422)) ([d50aef0](https://github.com/inkatze/planwright/commit/d50aef0cecb3cab9d5fd0362b5a7a8835bfd565a))
* **fleet:** give the stream-json rung a close verb and a single-initiator launch ([#399](https://github.com/inkatze/planwright/issues/399)) ([f6f3e2b](https://github.com/inkatze/planwright/commit/f6f3e2b6e12b1cc9ab2c8196f1c46b8997a1773e))
* **guards:** fail the gate on a guard the gate never runs ([#424](https://github.com/inkatze/planwright/issues/424)) ([dec28f1](https://github.com/inkatze/planwright/commit/dec28f1b2ac79c9de344cc41f4b1b517a18d9b75))
* **spec:** fleet-messaging kickoff sign-off ([#426](https://github.com/inkatze/planwright/issues/426)) ([ccdebb7](https://github.com/inkatze/planwright/commit/ccdebb78d31fa9f65b2670cbe2e6fd6399dde571))


### Bug Fixes

* **allocation:** run the escalation feedback loop at a unit's terminal states ([#413](https://github.com/inkatze/planwright/issues/413)) ([3877751](https://github.com/inkatze/planwright/commit/3877751a02f11b4b8052aab99db3dea7c0412894))
* **ci:** lint the PR title on a trigger that can re-check a correction ([#420](https://github.com/inkatze/planwright/issues/420)) ([6f38a80](https://github.com/inkatze/planwright/commit/6f38a80a79abf133057ccb0a4f9306b0ad76e1e2))
* **ci:** stop a frozen commit subject reddening a pull request forever ([#425](https://github.com/inkatze/planwright/issues/425)) ([a1b80d3](https://github.com/inkatze/planwright/commit/a1b80d32908f3398adde78fc80b1ac2fdc4094fa))
* **fleet:** fail closed when the supervisor cannot record or probe its worker ([#427](https://github.com/inkatze/planwright/issues/427)) ([8fec7ea](https://github.com/inkatze/planwright/commit/8fec7ea7a358e65be6de50e5fe2ceb0327599598))
* **test:** close the supervisor the registration fixture leaked every run ([#423](https://github.com/inkatze/planwright/issues/423)) ([a527b86](https://github.com/inkatze/planwright/commit/a527b86e24ea98fd20a9b57e9cbba38490da6df8))

## [0.37.0](https://github.com/inkatze/planwright/compare/v0.36.0...v0.37.0) (2026-09-07)


### Features

* **allocation:** let a worker ask for a different model tier ([#407](https://github.com/inkatze/planwright/issues/407)) ([08953c9](https://github.com/inkatze/planwright/commit/08953c9429b2b38ec95da15bb42aa376e155a2f9))
* **allocation:** per-step selection keys, applied one-directionally ([#411](https://github.com/inkatze/planwright/issues/411)) ([038b8e0](https://github.com/inkatze/planwright/commit/038b8e0d471f7d14819e858d86414298e48fe3b7))
* **allocation:** record an observation when a unit needed more than it started with ([#389](https://github.com/inkatze/planwright/issues/389)) ([a1d2f31](https://github.com/inkatze/planwright/commit/a1d2f314e9e50dd18cfc4fe08e1f08dc0e59d293))
* **allocation:** resolve a launch tier at every launch point, not just the fleet ([#412](https://github.com/inkatze/planwright/issues/412)) ([743ef80](https://github.com/inkatze/planwright/commit/743ef80232e1908cda3d08b281880adeab1871f3))
* **fleet:** classify every worker into four positive states with its owner ([#400](https://github.com/inkatze/planwright/issues/400)) ([e69806c](https://github.com/inkatze/planwright/commit/e69806c1cfdef49fd9352dfad14853e3ef3d93b9))
* **fleet:** register every dispatch and stamp it with its tower ([#387](https://github.com/inkatze/planwright/issues/387)) ([01c58e4](https://github.com/inkatze/planwright/commit/01c58e4e49a7a899ef0a8267fbc9f74cf7f2f97d))
* **guard:** screen committed coordination artifacts for peer operational detail ([#396](https://github.com/inkatze/planwright/issues/396)) ([d34475f](https://github.com/inkatze/planwright/commit/d34475f13b2718b75940befee23116d95e2806ec))
* **guards:** flag cd substitutions missing unset CDPATH, pin lint:md template scope ([#398](https://github.com/inkatze/planwright/issues/398)) ([abdf9d9](https://github.com/inkatze/planwright/commit/abdf9d9ae5fb83af3a90562efa0e399a1821d2a0))
* **guards:** follow the mise task graph when keeping evals out of CI ([#397](https://github.com/inkatze/planwright/issues/397)) ([8383643](https://github.com/inkatze/planwright/commit/8383643370eaaf6a8c215b18397214bf6c921b4c))
* **release:** skip the release proposal while a publish is pending ([#382](https://github.com/inkatze/planwright/issues/382)) ([c3a8465](https://github.com/inkatze/planwright/commit/c3a846558c57210d96d15a6a6417c7e396ba626e))
* **skills:** cross-check enumerated claims at drafting and sign-off ([#392](https://github.com/inkatze/planwright/issues/392)) ([3acdc8e](https://github.com/inkatze/planwright/commit/3acdc8ea330fa4a144269a1cd49ab6f668acbba9))
* **spec-kickoff:** re-anchor before the push when a fix lands after sign-off ([#395](https://github.com/inkatze/planwright/issues/395)) ([77b6ae1](https://github.com/inkatze/planwright/commit/77b6ae16cb989e3df55ae08922bc94ea28d32e81))
* **spec:** prose-disposition kickoff sign-off ([#410](https://github.com/inkatze/planwright/issues/410)) ([dc0442a](https://github.com/inkatze/planwright/commit/dc0442a9e9aea6240073ed848d80055ec5bab9f8))


### Bug Fixes

* **allocation:** hold the ledger health check to the grammar append enforces ([#404](https://github.com/inkatze/planwright/issues/404)) ([76f1ff9](https://github.com/inkatze/planwright/commit/76f1ff9133dc9c4de14ff41e0692655585a7781b))
* **fleet:** stop reading a killed worker's result frame as a completion ([#408](https://github.com/inkatze/planwright/issues/408)) ([d094274](https://github.com/inkatze/planwright/commit/d094274e7d04904027e664384b3f6f6b528a91df))

## [0.36.0](https://github.com/inkatze/planwright/compare/v0.35.0...v0.36.0) (2026-09-02)


### Features

* **spec:** tower-front-door kickoff sign-off ([#377](https://github.com/inkatze/planwright/issues/377)) ([045861c](https://github.com/inkatze/planwright/commit/045861cca0d5b20aceffdb91a1c1e57fdeaf60e6))

## [0.35.0](https://github.com/inkatze/planwright/compare/v0.34.0...v0.35.0) (2026-08-31)


### Features

* **allocation:** adapt a unit's tier from its own ledger at each launch ([#370](https://github.com/inkatze/planwright/issues/370)) ([0988084](https://github.com/inkatze/planwright/commit/098808442dc583aca891f30a4ef4d7ba95da5217))
* **allocation:** resolve model and effort at every launch point ([#357](https://github.com/inkatze/planwright/issues/357)) ([7af710c](https://github.com/inkatze/planwright/commit/7af710c7f1d99ccec5ebe9f61b15570fa7a92ee6))
* **doctrine:** arbitrate what reaches the operator versus what the record keeps ([#362](https://github.com/inkatze/planwright/issues/362)) ([14763bb](https://github.com/inkatze/planwright/commit/14763bbfdb6ccb982cdcc663967d855b5a353e98))
* **doctrine:** give every worker resource an open, a close, and a stuck-detector ([#358](https://github.com/inkatze/planwright/issues/358)) ([f536eed](https://github.com/inkatze/planwright/commit/f536eed421dbd947232b706aafdb0f3c7214973f))
* **drain:** reconcile the gate evaluator with the six-status lifecycle (task 4) ([#367](https://github.com/inkatze/planwright/issues/367)) ([ff1f67b](https://github.com/inkatze/planwright/commit/ff1f67b86cb363fa724de922c34473a83fbf3eb4))
* **execute-task:** keep the converging branch current with main ([#359](https://github.com/inkatze/planwright/issues/359)) ([3d757f3](https://github.com/inkatze/planwright/commit/3d757f3661606d754c0f3295d0b099a0aa4399dd))
* **fence:** claim a unit on origin so two towers cannot dispatch it ([#369](https://github.com/inkatze/planwright/issues/369)) ([3db8932](https://github.com/inkatze/planwright/commit/3db893273612327cf08da06e1e96c7810fb3e8c1))
* **fleet:** per-tower checkouts with a fast-forward-only main sync ([#360](https://github.com/inkatze/planwright/issues/360)) ([885bccc](https://github.com/inkatze/planwright/commit/885bccc68a487d5bfefe7eac83f79c0b06cdd996))
* **guard:** screen the tree and commits for purged identifiers (guard-coverage task 3) ([#373](https://github.com/inkatze/planwright/issues/373)) ([02b1ddf](https://github.com/inkatze/planwright/commit/02b1ddfa835e8907d5e6dd1b7840f33ef3af5d80))
* **guard:** stand up the anchor-freshness guard and its pre-commit mirror (anchor-integrity task 4) ([#354](https://github.com/inkatze/planwright/issues/354)) ([73dd75f](https://github.com/inkatze/planwright/commit/73dd75fdfef407a73ef9a287ffecafacde840c7b))
* **guard:** tether three doc restatements to the artifacts they restate (guard-coverage task 9) ([#366](https://github.com/inkatze/planwright/issues/366)) ([c33a34b](https://github.com/inkatze/planwright/commit/c33a34b70cc7c044652c5948340f9fbd1007fd6d))
* **hooks:** pin every hook payload and stop registering the one that refuses ([#368](https://github.com/inkatze/planwright/issues/368)) ([c343385](https://github.com/inkatze/planwright/commit/c3433855d5f70768862afc3314ca80538f2beedd))
* **inception:** bundle validator and venture hygiene scaffold (task 2) ([#364](https://github.com/inkatze/planwright/issues/364)) ([93c20d4](https://github.com/inkatze/planwright/commit/93c20d4bfbe1e80e8a9c9b508beeb423a10bf07f))
* **release:** record the bootstrap-sha finding; halt task 10 on contract drift ([#361](https://github.com/inkatze/planwright/issues/361)) ([b98da2b](https://github.com/inkatze/planwright/commit/b98da2b325718037a506f04f24a7393703a04752))
* **skills:** make act-on-findings skills re-anchor the specs they edit ([#365](https://github.com/inkatze/planwright/issues/365)) ([7bf8dce](https://github.com/inkatze/planwright/commit/7bf8dce51f32dbbf32ef3d3fc0bfbc2deebcab6c))
* **spec-parse:** give the line-80 format grammar one home (task 8) ([#355](https://github.com/inkatze/planwright/issues/355)) ([7eaff04](https://github.com/inkatze/planwright/commit/7eaff042e627fc725727861af60badf5ed2de487))
* **spec:** cover the release-please bootstrap race in release-hardening ([#353](https://github.com/inkatze/planwright/issues/353)) ([2e6ada8](https://github.com/inkatze/planwright/commit/2e6ada840583c5d06cb9e04de10c1bb7922e08de))
* **spec:** model-allocation kickoff sign-off ([#356](https://github.com/inkatze/planwright/issues/356)) ([46481ae](https://github.com/inkatze/planwright/commit/46481aeaa3621348d33f4d3c4f30997cf418b820))
* **spec:** operator-dialogue extension kickoff sign-off ([#351](https://github.com/inkatze/planwright/issues/351)) ([08841c0](https://github.com/inkatze/planwright/commit/08841c0f072d7bd406d9a0e04f7684bd796b1359))


### Bug Fixes

* **instructions:** diet the polish start-load back past its restoration target ([#375](https://github.com/inkatze/planwright/issues/375)) ([7407973](https://github.com/inkatze/planwright/commit/7407973e7860018d914e7714796b7ad6e3ff06a3))
* **test:** pin the SIGTERM case by holding the engine in the locked append ([#376](https://github.com/inkatze/planwright/issues/376)) ([18efdf7](https://github.com/inkatze/planwright/commit/18efdf74eb4e700432e139b2ffc46b67b233256e))

## [0.34.0](https://github.com/inkatze/planwright/compare/v0.33.0...v0.34.0) (2026-08-25)


### ⚠ BREAKING CHANGES

* **anchor:** an anchor recorded before this change no longer recomputes. Adopter bundles need the one-time self-re-anchor documented in docs/getting-started.md and doctrine/spec-format.md (Execution validity): classify the anchored-content delta first, then take the machine expression-only entry or, for a meaning-class delta, the re-review ritual the bundle status admits.

### Features

* **anchor:** narrow the content anchor and re-anchor every bundle (anchor-integrity tasks 2+3) ([#344](https://github.com/inkatze/planwright/issues/344)) ([eedad48](https://github.com/inkatze/planwright/commit/eedad48d46ae1999f36cda01e05dbafab6869dd4))
* **guard:** pin the fork-PR posture with a workflow-posture check ([#346](https://github.com/inkatze/planwright/issues/346)) ([731def5](https://github.com/inkatze/planwright/commit/731def53fa2a4525a957c255f0a518ceae4c5112))
* **inception:** domain, lens, evidence, and storage-class doctrine (task 3) ([#345](https://github.com/inkatze/planwright/issues/345)) ([b78ea4e](https://github.com/inkatze/planwright/commit/b78ea4ed9ba138b3b25dd66dce7a030c51cc21d2))
* **spec-parse:** grammar-keyed parser and validator landing (task 6) ([#350](https://github.com/inkatze/planwright/issues/350)) ([1bd20ee](https://github.com/inkatze/planwright/commit/1bd20eeb905bec807c98068ae848faaf488cc23d))
* **spec:** fleet-lifecycle-closure kickoff sign-off ([#347](https://github.com/inkatze/planwright/issues/347)) ([db55986](https://github.com/inkatze/planwright/commit/db5598686d9a1068b59414239d4a662bf4be9ff4))

## [0.33.0](https://github.com/inkatze/planwright/compare/v0.32.1...v0.33.0) (2026-07-30)


### Features

* **ready-guard:** deny-emitting PreToolUse guard on the draft-&gt;ready flip ([#336](https://github.com/inkatze/planwright/issues/336)) ([5f2818d](https://github.com/inkatze/planwright/commit/5f2818de57281555fb66774fe541531a67eec0da))

## [0.32.1](https://github.com/inkatze/planwright/compare/v0.32.0...v0.32.1) (2026-07-28)


### Bug Fixes

* **command-guard:** narrow three over-broad screens that defer read-only pre-flight ([#330](https://github.com/inkatze/planwright/issues/330)) ([260b3dd](https://github.com/inkatze/planwright/commit/260b3dd7ffce72c4d2eb90236d69179b89ddd532))
* **fleet:** admit a verified merged PR as worktree-reclaim evidence ([#328](https://github.com/inkatze/planwright/issues/328)) ([c64ce20](https://github.com/inkatze/planwright/commit/c64ce203e9a6004b69b6ad39e9e84f8720c5310a))

## [0.32.0](https://github.com/inkatze/planwright/compare/v0.31.0...v0.32.0) (2026-07-27)


### Features

* **fleet:** rendered status dashboard (execution-backends task 8) ([#320](https://github.com/inkatze/planwright/issues/320)) ([7a9ae12](https://github.com/inkatze/planwright/commit/7a9ae123e61d791da53dd0356be2819e15efe90e))
* **spec-parse:** parked-map and Format-version parses into the shared lib ([#322](https://github.com/inkatze/planwright/issues/322)) ([7e7628f](https://github.com/inkatze/planwright/commit/7e7628f2bdbc2777379c3f71556287fcc6764519))

## [0.31.0](https://github.com/inkatze/planwright/compare/v0.30.0...v0.31.0) (2026-07-24)


### Features

* **backends:** full-session knob and default flip (execution-backends task 5) ([#316](https://github.com/inkatze/planwright/issues/316)) ([a1bde3c](https://github.com/inkatze/planwright/commit/a1bde3c367cf4b4888ce99411633d902cecb2e56))
* **backends:** headless-oneshot dispatch support (execution-backends task 3) ([#314](https://github.com/inkatze/planwright/issues/314)) ([38a6edc](https://github.com/inkatze/planwright/commit/38a6edcba7d04052cb6b2647229274a4b84b1aca))
* **backends:** stream-json-persistent supervisor backend (execution-backends task 4) ([#312](https://github.com/inkatze/planwright/issues/312)) ([7d8d337](https://github.com/inkatze/planwright/commit/7d8d337e06b8ea3318a9ee67c0461565e73c581d))
* **fleet:** agents-json idle oracle for worker liveness (execution-backends task 1) ([#308](https://github.com/inkatze/planwright/issues/308)) ([70f7d4a](https://github.com/inkatze/planwright/commit/70f7d4a8f988bad74605894fd7c9c4d88ca0b3bf))
* **fleet:** backend-agnostic CLI status view (execution-backends task 7) ([#315](https://github.com/inkatze/planwright/issues/315)) ([afe68ea](https://github.com/inkatze/planwright/commit/afe68eabe09e25f44104e30ff5b460b051b61c9c))
* **offload:** work-placement doctrine and /offload skill (execution-backends task 6) ([#311](https://github.com/inkatze/planwright/issues/311)) ([fc33b6c](https://github.com/inkatze/planwright/commit/fc33b6c521b31b1fa1b5c58bb178f047e5c33794))

## [0.30.0](https://github.com/inkatze/planwright/compare/v0.29.0...v0.30.0) (2026-07-23)


### Features

* **backends:** extend capability contract and registry to the 8-field advertisement ([#307](https://github.com/inkatze/planwright/issues/307)) ([46482da](https://github.com/inkatze/planwright/commit/46482da08193ed818ce144d98dcb62f56b0e07b7))
* **doctrine:** add assume-multiplicity and deterministic-attention fleet coordination floors ([#299](https://github.com/inkatze/planwright/issues/299)) ([9ddc764](https://github.com/inkatze/planwright/commit/9ddc76428045e39ede183a33e7239766d6b48b20))
* **fleet:** cross-tower presence publish, discover, and liveness ([#305](https://github.com/inkatze/planwright/issues/305)) ([9151419](https://github.com/inkatze/planwright/commit/9151419eb19518f32147cd59c37975cbdba744d2))
* **guards:** git hook backstop with wire step and detection check (guard-coverage task 2) ([#302](https://github.com/inkatze/planwright/issues/302)) ([5953cd2](https://github.com/inkatze/planwright/commit/5953cd27befd192dd732660a4fe973e4bdc38830))
* **inception:** inception-format doctrine (task 1) ([#300](https://github.com/inkatze/planwright/issues/300)) ([5f87432](https://github.com/inkatze/planwright/commit/5f874324a19c645345b6e9dd955f7cc17a12404c))
* **spec-parse:** found shared spec-parse lib and re-point extract_tasks ([#301](https://github.com/inkatze/planwright/issues/301)) ([f4db79f](https://github.com/inkatze/planwright/commit/f4db79f4901caf7419404417a41714685297120b))
* **spec:** execution-backends kickoff sign-off ([#304](https://github.com/inkatze/planwright/issues/304)) ([b569b1b](https://github.com/inkatze/planwright/commit/b569b1b652f456267fcc0c16d6e6a51b746b7288))
* **spec:** merge-currency-guard kickoff sign-off ([#276](https://github.com/inkatze/planwright/issues/276)) ([7ed0f28](https://github.com/inkatze/planwright/commit/7ed0f288a323bf17b8d67f48c55beee195eb5ce5))

## [0.29.0](https://github.com/inkatze/planwright/compare/v0.28.0...v0.29.0) (2026-07-22)


### Features

* **operator-dialogue:** kickoff acceptance invariants, persona pilots, rubric audit (task 6) ([#296](https://github.com/inkatze/planwright/issues/296)) ([d4a6604](https://github.com/inkatze/planwright/commit/d4a66042b7199ff697dd03a3beceec5d03cc1bef))
* **spec:** concurrent-orchestrator-coordination kickoff sign-off ([#295](https://github.com/inkatze/planwright/issues/295)) ([5140d2a](https://github.com/inkatze/planwright/commit/5140d2ae04fe7a08c54ca5be181017aaad6760b6))

## [0.28.0](https://github.com/inkatze/planwright/compare/v0.27.0...v0.28.0) (2026-07-21)


### Features

* **fleet:** configurable budget-aware model allocation & degrade ladder (task 10) ([#287](https://github.com/inkatze/planwright/issues/287)) ([641de7d](https://github.com/inkatze/planwright/commit/641de7d09d6a74dddb883c78b5f1808a28463a30))
* **self-review:** render-based no-arg spec resolution (skill-rigor task 3) ([#292](https://github.com/inkatze/planwright/issues/292)) ([8648de0](https://github.com/inkatze/planwright/commit/8648de011a5aa31e8d4eef0d678031f196e8cb70))
* **spec-draft:** inline self-critique lens in review-and-validate (task 2) ([#288](https://github.com/inkatze/planwright/issues/288)) ([1249553](https://github.com/inkatze/planwright/commit/124955380cf1de86fdfc94600e751e87d1714566))
* **spec-kickoff:** adaptive-level calibration in the kickoff dialogue (task 4) ([#294](https://github.com/inkatze/planwright/issues/294)) ([8e32f6e](https://github.com/inkatze/planwright/commit/8e32f6e3eabf2012016a872590560613ec0e344a))
* **spec-kickoff:** instantiate interaction disciplines in-band (task 3) ([#290](https://github.com/inkatze/planwright/issues/290)) ([15c6f06](https://github.com/inkatze/planwright/commit/15c6f0659f0547319fac03c958095512595f349a))

## [0.27.0](https://github.com/inkatze/planwright/compare/v0.26.0...v0.27.0) (2026-07-21)


### Features

* **fleet-autonomy:** credit-continuation recovery (task 11) ([#282](https://github.com/inkatze/planwright/issues/282)) ([4b046da](https://github.com/inkatze/planwright/commit/4b046da674d97e2971166d6f4c4bc2240066cf5d))
* **fleet:** proactive shared-aware /usage budget gate + restriction ladder (task 9) ([#284](https://github.com/inkatze/planwright/issues/284)) ([9e4c724](https://github.com/inkatze/planwright/commit/9e4c7248c303334ab7eee1a491b2bf7ad4bf8c66))
* **operator-dialogue:** behavioral eval harness scaffold (task 5) ([#279](https://github.com/inkatze/planwright/issues/279)) ([3cec425](https://github.com/inkatze/planwright/commit/3cec42598c4636c86009971591e5a273d7604f05))
* **operator-dialogue:** self-contained-confirmation rule and structural check (task 2) ([#281](https://github.com/inkatze/planwright/issues/281)) ([7e74539](https://github.com/inkatze/planwright/commit/7e74539be1b403da56368690e7c9da7bf30d3e9f))
* **operator-dialogue:** widen interaction-style to every attended surface (task 1) ([#277](https://github.com/inkatze/planwright/issues/277)) ([2830cb1](https://github.com/inkatze/planwright/commit/2830cb1ecc8acb02c6cd1a347121cdd86f2df9ef))
* **spec-kickoff:** mid-walk lens + post-lens stale-reference sweep (task 7) ([#286](https://github.com/inkatze/planwright/issues/286)) ([f2ec9d0](https://github.com/inkatze/planwright/commit/f2ec9d07b53a2f640cede0e9c386d20613d373d2))
* **spec-kickoff:** pre-flip lint + recorded-claim re-derivation (task 5) ([#283](https://github.com/inkatze/planwright/issues/283)) ([381d87f](https://github.com/inkatze/planwright/commit/381d87f429729ecc0b89791824f485054fd9a09a))
* **spec-kickoff:** ready-flip CI gate + wait-bound config (task 6) ([#285](https://github.com/inkatze/planwright/issues/285)) ([0b237b6](https://github.com/inkatze/planwright/commit/0b237b6fd81de9624ede811a720e9d3dff410a91))

## [0.26.0](https://github.com/inkatze/planwright/compare/v0.25.0...v0.26.0) (2026-07-21)


### Features

* **fleet-hardening:** deterministic D-36 branch naming in the tmux dispatch primitive (task 10) ([#274](https://github.com/inkatze/planwright/issues/274)) ([e079116](https://github.com/inkatze/planwright/commit/e079116a12451856534c6fd59a3ecb96e9cf818e))
* **fleet-hardening:** fallback pane-state detector, footer-only debounced backstop (task 3) ([#263](https://github.com/inkatze/planwright/issues/263)) ([ae35dd6](https://github.com/inkatze/planwright/commit/ae35dd6eadfa9700bc232be0b61bb4e39d6a6ec2))
* **fleet-hardening:** fetch-before-gate dispatch freshness and merge detection ([#257](https://github.com/inkatze/planwright/issues/257)) ([bd54f7d](https://github.com/inkatze/planwright/commit/bd54f7d6ef130e304eb65750fc2b0dd8acff97d3))
* **fleet-hardening:** fork-park attention via the Notification hook (Task 2) ([#259](https://github.com/inkatze/planwright/issues/259)) ([044dd89](https://github.com/inkatze/planwright/commit/044dd891aad7153190c39698c5b59808b369c88d))
* **fleet-hardening:** ghost-text pin in the dispatch launch primitive (task 5) ([#264](https://github.com/inkatze/planwright/issues/264)) ([c6002aa](https://github.com/inkatze/planwright/commit/c6002aa2ee1f69857895881e008dede7a4d727d1))
* **fleet-hardening:** sanctioned tower-observation-to-main carry path (task 9) ([#271](https://github.com/inkatze/planwright/issues/271)) ([5db7bad](https://github.com/inkatze/planwright/commit/5db7badbf3de037a52991d160adeda4b17612d78))
* **fleet-hardening:** structured worker-to-tower decision channel (task 4) ([#268](https://github.com/inkatze/planwright/issues/268)) ([6274bb5](https://github.com/inkatze/planwright/commit/6274bb5fd1d5cb5b2c38c83beac5c44472855643))
* **instruction-headroom:** closing verification and guidance re-land (task 11) ([#273](https://github.com/inkatze/planwright/issues/273)) ([1dc9550](https://github.com/inkatze/planwright/commit/1dc9550b34dceca7b0c876a5e688d670c63ac8cb))
* **instruction-headroom:** execute-task body diet (task 7) ([#266](https://github.com/inkatze/planwright/issues/266)) ([e42ef44](https://github.com/inkatze/planwright/commit/e42ef44d3739ec74ffc508780cb00d150b842f15))
* **instruction-headroom:** guard reverse use-site check (task 5) ([#262](https://github.com/inkatze/planwright/issues/262)) ([db2ec7c](https://github.com/inkatze/planwright/commit/db2ec7c87278ff654b1ba2bba8a95cde9678922e))


### Bug Fixes

* **fleet-hardening:** fork-park survives turn-end Stop (idle_prompt/Stop async race) ([#265](https://github.com/inkatze/planwright/issues/265)) ([ce1a1b8](https://github.com/inkatze/planwright/commit/ce1a1b851bb90b107cdbe5cb641c7ba5539fde95))

## [0.25.0](https://github.com/inkatze/planwright/compare/v0.24.0...v0.25.0) (2026-07-20)


### Features

* **fleet-hardening:** correct-glob allow-rule discipline & check (Task 6) ([#255](https://github.com/inkatze/planwright/issues/255)) ([96d35f9](https://github.com/inkatze/planwright/commit/96d35f95f6bf6469db4ff4c6c7e0d30bd640cfee))
* **fleet-hardening:** tower command-guard & tower-settings profile (task 7) ([#256](https://github.com/inkatze/planwright/issues/256)) ([5a4abad](https://github.com/inkatze/planwright/commit/5a4abadff3d97f54b1dd5ebbe0036a44a0827634))
* **instruction-hygiene:** pending-diet Task field on audit surface, derived offender expectations (task 4) ([#254](https://github.com/inkatze/planwright/issues/254)) ([b3f1357](https://github.com/inkatze/planwright/commit/b3f13571769ad2598703ce54aae907706436fdd0))

## [0.24.0](https://github.com/inkatze/planwright/compare/v0.23.0...v0.24.0) (2026-07-19)


### Features

* **instruction-hygiene:** capped charge for exempt docs on aggregates (task 3) ([#251](https://github.com/inkatze/planwright/issues/251)) ([c3e471f](https://github.com/inkatze/planwright/commit/c3e471f5566895c3db69c12dccf0090724bb64f9))
* **instruction-hygiene:** guard headroom floors, margins, declared-exception + raise (task 2) ([#246](https://github.com/inkatze/planwright/issues/246)) ([bc81dcb](https://github.com/inkatze/planwright/commit/bc81dcbcd0bb25787ff73b05f8682f5d0b12ada6))
* **instruction-hygiene:** headroom policy (floors, ladder, capped charge) ([#232](https://github.com/inkatze/planwright/issues/232)) ([0a6cd30](https://github.com/inkatze/planwright/commit/0a6cd30c0eaff0a118248eebd6e6be2e60766b64))
* **release-hardening:** canonicalize and contain the version_file path ([#243](https://github.com/inkatze/planwright/issues/243)) ([9416696](https://github.com/inkatze/planwright/commit/9416696da0b240b41f4a4a5987e45c9eee56647c))
* **release:** add mise run release-arm task wrapper ([#242](https://github.com/inkatze/planwright/issues/242)) ([8a7cee8](https://github.com/inkatze/planwright/commit/8a7cee8e3caee7420c06b35bdd874b984eaea15a))
* **release:** add require_ci knob to relax only the NONE publish verdict ([#249](https://github.com/inkatze/planwright/issues/249)) ([fa48a44](https://github.com/inkatze/planwright/commit/fa48a44ee7ab7f467602878dcb46b913c6a4f68f))
* **release:** fail-closed comparator signaling ([#248](https://github.com/inkatze/planwright/issues/248)) ([f30d81b](https://github.com/inkatze/planwright/commit/f30d81b98132a99ae664acc4cc8d3f1ef42f6071))
* **release:** shared rl_ci_state with workflow-scoped window-lock exclusion ([#247](https://github.com/inkatze/planwright/issues/247)) ([e1a6e3b](https://github.com/inkatze/planwright/commit/e1a6e3bdb18c268cf3d7e878078b57f154855db8))
* **spec:** fleet-hardening kickoff sign-off ([#245](https://github.com/inkatze/planwright/issues/245)) ([1112bc4](https://github.com/inkatze/planwright/commit/1112bc4df78903e47721bc11e34773bc29467a9c))

## [0.23.0](https://github.com/inkatze/planwright/compare/v0.22.0...v0.23.0) (2026-07-19)


### Features

* **skills:** resolve plugin scripts by literal path in dispatching skills ([#236](https://github.com/inkatze/planwright/issues/236)) ([e907ade](https://github.com/inkatze/planwright/commit/e907ade4d8136ad96a2240ff22481aa7b062ef3b))
* **spec:** worker-permission-ergonomics kickoff sign-off ([#234](https://github.com/inkatze/planwright/issues/234)) ([82f4ffb](https://github.com/inkatze/planwright/commit/82f4ffbd18c20c95d69aa9f67d1318457b6fd360))
* **worker-permission-ergonomics:** wire auto-approve hook into worker-settings ([#238](https://github.com/inkatze/planwright/issues/238)) ([abfad1b](https://github.com/inkatze/planwright/commit/abfad1baa6b958ffbe1796697058db2aaec459be))
* **worker-permission-ergonomics:** worker command-guard PreToolUse hook ([#237](https://github.com/inkatze/planwright/issues/237)) ([8543bfb](https://github.com/inkatze/planwright/commit/8543bfb623137a1a5a0b3b70413088e2d397d6f9))

## [0.22.0](https://github.com/inkatze/planwright/compare/v0.21.0...v0.22.0) (2026-07-18)


### Features

* **fleet:** fleet-stats rendering and the statusline notification channel (fleet-autonomy task 8) ([#229](https://github.com/inkatze/planwright/issues/229)) ([21c56e9](https://github.com/inkatze/planwright/commit/21c56e90546580fda593c5bfbc10f92a615ddb4a))

## [0.21.0](https://github.com/inkatze/planwright/compare/v0.20.0...v0.21.0) (2026-07-18)


### Features

* **fleet:** peer-pane /context context-budget corroboration (fleet-autonomy task 5) ([#215](https://github.com/inkatze/planwright/issues/215)) ([2226446](https://github.com/inkatze/planwright/commit/22264463ccfe28a9b4179558a452518ebd3ca72a))

## [0.20.0](https://github.com/inkatze/planwright/compare/v0.19.0...v0.20.0) (2026-07-18)


### Features

* **fleet:** cleanup, housekeeping sweep & reconcile backstop (fleet-autonomy task 4) ([#216](https://github.com/inkatze/planwright/issues/216)) ([7aeebdd](https://github.com/inkatze/planwright/commit/7aeebdd02452775293503391f9c0227bbb789c2d))
* **fleet:** push-based worker liveness, classifier, crash-loop backoff (fleet-autonomy task 2) ([#214](https://github.com/inkatze/planwright/issues/214)) ([0cf90b1](https://github.com/inkatze/planwright/commit/0cf90b1ff8306a9dacd8fbde9c8cb2d0d99bd58d))
* **spec:** anchor-integrity kickoff sign-off ([#223](https://github.com/inkatze/planwright/issues/223)) ([15a0217](https://github.com/inkatze/planwright/commit/15a02171502122a18d185f1dd16fa7614b637efa))
* **spec:** guard-coverage kickoff sign-off ([#226](https://github.com/inkatze/planwright/issues/226)) ([72d66ee](https://github.com/inkatze/planwright/commit/72d66ee8a3e9b22ab55eface41a332efdf498e1d))
* **spec:** operator-dialogue kickoff sign-off ([#225](https://github.com/inkatze/planwright/issues/225)) ([938cf85](https://github.com/inkatze/planwright/commit/938cf85b40a217897e6f3bb184478fa611163e0a))
* **spec:** release-hardening kickoff sign-off ([#222](https://github.com/inkatze/planwright/issues/222)) ([c6bd51b](https://github.com/inkatze/planwright/commit/c6bd51b19d7dee0a6b2d1dcf1a6ec81369651bde))

## [0.19.0](https://github.com/inkatze/planwright/compare/v0.18.0...v0.19.0) (2026-07-17)


### Features

* **fleet:** tower-liveness watchdog and crash recovery (fleet-autonomy task 3) ([#217](https://github.com/inkatze/planwright/issues/217)) ([f379061](https://github.com/inkatze/planwright/commit/f379061876f2a4d155f79592914e64c38e8cca5d))

## [0.18.0](https://github.com/inkatze/planwright/compare/v0.17.0...v0.18.0) (2026-07-17)


### Features

* **fleet:** resource governance: model, throttle, and auto-mode guards (task 7) ([#213](https://github.com/inkatze/planwright/issues/213)) ([b44b2d5](https://github.com/inkatze/planwright/commit/b44b2d5674553fee15c79fd75486f189176fe962))

## [0.17.0](https://github.com/inkatze/planwright/compare/v0.16.0...v0.17.0) (2026-07-17)


### Features

* **spec:** format-grammar kickoff sign-off ([#219](https://github.com/inkatze/planwright/issues/219)) ([363c1d5](https://github.com/inkatze/planwright/commit/363c1d56daa0a4fd89c0bb4f46796a29b939817b))
* **spec:** instruction-headroom kickoff sign-off ([#212](https://github.com/inkatze/planwright/issues/212)) ([6e24240](https://github.com/inkatze/planwright/commit/6e24240e51aca074fac9eed4410ee23cc12b683e))
* **spec:** skill-rigor kickoff sign-off ([#211](https://github.com/inkatze/planwright/issues/211)) ([d4b4afa](https://github.com/inkatze/planwright/commit/d4b4afa0c85886a357f752a6929ee10da8017531))

## [0.16.0](https://github.com/inkatze/planwright/compare/v0.15.1...v0.16.0) (2026-07-17)


### Features

* **fleet:** shared floors and daemon infrastructure (fleet-autonomy task 1) ([#207](https://github.com/inkatze/planwright/issues/207)) ([a7f6813](https://github.com/inkatze/planwright/commit/a7f6813f2f0d355b5cebb9b15d47b4cb95006d72))

## [0.15.1](https://github.com/inkatze/planwright/compare/v0.15.0...v0.15.1) (2026-07-17)


### Bug Fixes

* **doctrine:** resolve-rule-doc self-locates core doctrine ([#206](https://github.com/inkatze/planwright/issues/206)) ([835ec92](https://github.com/inkatze/planwright/commit/835ec92e3c66f27861a5e37d97ad1417ce58a1ed))

## [0.15.0](https://github.com/inkatze/planwright/compare/v0.14.1...v0.15.0) (2026-07-17)


### Features

* **fleet:** prevent dispatch ghost-text via CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION ([#205](https://github.com/inkatze/planwright/issues/205)) ([ea77871](https://github.com/inkatze/planwright/commit/ea7787108d718027889a9cfcebf4c681bc707292))

## [0.14.1](https://github.com/inkatze/planwright/compare/v0.14.0...v0.14.1) (2026-07-17)


### Bug Fixes

* **sync:** fail closed on a present-but-unreadable requirements.md ([#203](https://github.com/inkatze/planwright/issues/203)) ([fd901f2](https://github.com/inkatze/planwright/commit/fd901f288ba89247cdf2b3aed80bc445928f6fab))

## [0.14.0](https://github.com/inkatze/planwright/compare/v0.13.0...v0.14.0) (2026-07-16)


### Features

* **migrate:** one-shot v1-to-v2 spec migration and live-bundle cutover ([#199](https://github.com/inkatze/planwright/issues/199)) ([1c7d620](https://github.com/inkatze/planwright/commit/1c7d6201413e05e814ad868d1c55619dfad6aabb))

## [0.13.0](https://github.com/inkatze/planwright/compare/v0.12.0...v0.13.0) (2026-07-16)


### Features

* **docs:** version-2 state-layer docs and completion-annotation supersession (Task 8) ([#197](https://github.com/inkatze/planwright/issues/197)) ([d75bd37](https://github.com/inkatze/planwright/commit/d75bd37be5fd7f239d7ef55a139f21aaa6c1f1d5))
* **select:** selector and gate re-sourcing for format-version 2 (invariant-tasks Task 5) ([#196](https://github.com/inkatze/planwright/issues/196)) ([1b3d551](https://github.com/inkatze/planwright/commit/1b3d5517d420459cf24ed74e2538800da907813e))

## [0.12.0](https://github.com/inkatze/planwright/compare/v0.11.0...v0.12.0) (2026-07-15)


### Features

* **skills:** reconcile state-layer skills for format-version 2 (Task 7) ([#194](https://github.com/inkatze/planwright/issues/194)) ([71f2708](https://github.com/inkatze/planwright/commit/71f270859c44a439e6294bfc4f613b36bd84c67b))
* **state:** version-key the tasks.md writer and ledger guard for format-version 2 ([#193](https://github.com/inkatze/planwright/issues/193)) ([517b2f5](https://github.com/inkatze/planwright/commit/517b2f573ab83e3192be2e77fbbc51bd330d9d09))

## [0.11.0](https://github.com/inkatze/planwright/compare/v0.10.0...v0.11.0) (2026-07-15)


### Features

* **status:** derived status render surface (invariant-tasks Task 3) ([#188](https://github.com/inkatze/planwright/issues/188)) ([a0a69b1](https://github.com/inkatze/planwright/commit/a0a69b18093b1097daac11d02b1e0dbba8e125e9))

## [0.10.0](https://github.com/inkatze/planwright/compare/v0.9.0...v0.10.0) (2026-07-15)


### Features

* **doctrine:** define spec-format format-version 2 (invariant ledger) ([#181](https://github.com/inkatze/planwright/issues/181)) ([ca0faa6](https://github.com/inkatze/planwright/commit/ca0faa6a8430bdb1a2d7d060667aed8c822e5d8f))

## [0.9.0](https://github.com/inkatze/planwright/compare/v0.8.0...v0.9.0) (2026-07-15)


### Features

* **instruction-hygiene:** guard-catalog entry, docs, closeout audit (Task 8) ([#182](https://github.com/inkatze/planwright/issues/182)) ([3e49956](https://github.com/inkatze/planwright/commit/3e4995622b65c79273c000a3b89eb4dd770efbb9))

## [0.8.0](https://github.com/inkatze/planwright/compare/v0.7.0...v0.8.0) (2026-07-15)


### Features

* **instruction-hygiene:** diet residual start-load offenders (Task 7.5) ([#179](https://github.com/inkatze/planwright/issues/179)) ([2862196](https://github.com/inkatze/planwright/commit/28621969c0f631336a7127454e026509bc43f8b6))

## [0.7.0](https://github.com/inkatze/planwright/compare/v0.6.0...v0.7.0) (2026-07-15)


### Features

* **spec:** fleet-autonomy kickoff sign-off ([#177](https://github.com/inkatze/planwright/issues/177)) ([7871f57](https://github.com/inkatze/planwright/commit/7871f57d52a38cb2708ee36aa4e1b7c51ed5e021))

## [0.6.0](https://github.com/inkatze/planwright/compare/v0.5.0...v0.6.0) (2026-07-15)


### Features

* **instruction-hygiene:** diet /spec-kickoff, exempt spec-format (Task 7) ([#166](https://github.com/inkatze/planwright/issues/166)) ([99f3e08](https://github.com/inkatze/planwright/commit/99f3e088b645134a333e65fbaea64a3363fd36c6))

## [0.5.0](https://github.com/inkatze/planwright/compare/v0.4.0...v0.5.0) (2026-07-14)


### Features

* **catalog:** add release-tagging guard + versioning-scheme domain (Task 3) ([#159](https://github.com/inkatze/planwright/issues/159)) ([fe235bb](https://github.com/inkatze/planwright/commit/fe235bbdb354f53467ca3f44d1ffba50e6d4222f))
* **gate-wiring:** canonicalize pending-sign-off marker and add emit-time guard ([#150](https://github.com/inkatze/planwright/issues/150)) ([564aeaf](https://github.com/inkatze/planwright/commit/564aeaf12811c363d6328342a6fd1f60179052c9))
* **gate-wiring:** human-first PR-body assembly contract ([#149](https://github.com/inkatze/planwright/issues/149)) ([8197e2c](https://github.com/inkatze/planwright/commit/8197e2c20b5ca14950144b97aacca94d403edede))
* **instruction-hygiene:** diet /execute-task under size budgets (Task 6) ([#167](https://github.com/inkatze/planwright/issues/167)) ([f2587b3](https://github.com/inkatze/planwright/commit/f2587b3d53ea5975ee06cd2cdb9a88c31e06f7b7))
* **instruction-hygiene:** doctrine manifests in all skills (Task 3) ([#160](https://github.com/inkatze/planwright/issues/160)) ([b0765bc](https://github.com/inkatze/planwright/commit/b0765bc1781278fdd10c59877e4ac82f6e8ade52))
* **instruction-hygiene:** size guard, budget knobs, and audit mode (Task 2) ([#157](https://github.com/inkatze/planwright/issues/157)) ([38b15b3](https://github.com/inkatze/planwright/commit/38b15b3c4e01c3a857d8fbef4f3cfc3452ad58b6))
* **obs-consume:** consumption and archival mechanics (Task 4) ([#147](https://github.com/inkatze/planwright/issues/147)) ([ed800ac](https://github.com/inkatze/planwright/commit/ed800ac5abbeff4e22b2a00893e2b495a8368c87))
* **observations:** fragment-substrate cutover — skill reconciliation + migration (Tasks 5–6) ([#152](https://github.com/inkatze/planwright/issues/152)) ([84145b4](https://github.com/inkatze/planwright/commit/84145b4004b951b01130f1eeaa3734d360cdcf04))
* **observations:** render command and drain fragment surfacing (Task 3) ([#146](https://github.com/inkatze/planwright/issues/146)) ([51c5199](https://github.com/inkatze/planwright/commit/51c5199df737493491599270ad93694539ebf9e9))
* **orchestrate:** diet /orchestrate + eval-harness hardening; pilot deferred (Task 5) ([#169](https://github.com/inkatze/planwright/issues/169)) ([78f31bf](https://github.com/inkatze/planwright/commit/78f31bfb0c53a41e45e1ef40a7b7dc77ddfceeaa))
* **prompt-evals:** kept-eval runner, /orchestrate fixtures, CI-exclusion guard (Task 4) ([#162](https://github.com/inkatze/planwright/issues/162)) ([85942fd](https://github.com/inkatze/planwright/commit/85942fd79be51eabbfa48f2b9c2767d9e2463673))
* **release-window:** lock the untagged window with a required CI check ([#154](https://github.com/inkatze/planwright/issues/154)) ([9f3ea17](https://github.com/inkatze/planwright/commit/9f3ea17ef54dd9c3b87b9ae282405171f0b5276f))
* **release:** armed/watch mode for the signed publish flow (Task 10) ([#161](https://github.com/inkatze/planwright/issues/161)) ([68f2cfa](https://github.com/inkatze/planwright/commit/68f2cfa59fad9533a9bc018932995e05e1afc1d9))
* **release:** bookkeeping surfacing + mise run release wrapper ([#155](https://github.com/inkatze/planwright/issues/155)) ([92bca79](https://github.com/inkatze/planwright/commit/92bca79c9dbeed393195bb1c2003365bc7a64761))
* **release:** require signed release tags on this repo + release docs ([#156](https://github.com/inkatze/planwright/issues/156)) ([b932222](https://github.com/inkatze/planwright/commit/b93222284830870334aec05e4b48b1039a5a7313))
* **spec-format:** derived-content authoring guidance ([#151](https://github.com/inkatze/planwright/issues/151)) ([f42cb50](https://github.com/inkatze/planwright/commit/f42cb506d358b7bf4c8defa6146d2b6b3db23bb1))
* **spec:** inception kickoff sign-off ([#168](https://github.com/inkatze/planwright/issues/168)) ([3fbdbac](https://github.com/inkatze/planwright/commit/3fbdbacb26ee45587c93fb51034202c9db40d91c))


### Bug Fixes

* **release:** exclude window-lock from publish CI gate (unblock untagged-window publish) ([#163](https://github.com/inkatze/planwright/issues/163)) ([6983f2c](https://github.com/inkatze/planwright/commit/6983f2c39ec42434368333c35c1495fd52b631a6))

## [0.4.0](https://github.com/inkatze/planwright/compare/v0.3.0...v0.4.0) (2026-07-10)


### Features

* **doctrine:** add the autopilot-reflex rule doc ([#134](https://github.com/inkatze/planwright/issues/134)) ([db4e3f2](https://github.com/inkatze/planwright/commit/db4e3f2d3f13434feb99a2f7acd29af4a123d411))
* **doctrine:** instruction-hygiene rule doc (prompt-hygiene task 1) ([#133](https://github.com/inkatze/planwright/issues/133)) ([1758dee](https://github.com/inkatze/planwright/commit/1758deeffc1095a117a8906fd5c4fb5057fe7454))
* **doctrine:** release-tagging policy note (Task 2) ([#138](https://github.com/inkatze/planwright/issues/138)) ([a134bb2](https://github.com/inkatze/planwright/commit/a134bb22d1dd14180aca4fcdb37c1745cf01e7ed))
* **observations:** add check:obs fragment store CI guard ([#139](https://github.com/inkatze/planwright/issues/139)) ([5d58d84](https://github.com/inkatze/planwright/commit/5d58d845926d0db1604e5dc465ca3d661e0cfa0e))
* **observations:** obs-record fragment recording substrate (Task 1) ([#135](https://github.com/inkatze/planwright/issues/135)) ([6c80f10](https://github.com/inkatze/planwright/commit/6c80f10b158273f5c939ad80aaa16f8fff39cfc6))
* **output-hygiene:** memory-link neutralization rule and standing guard ([#141](https://github.com/inkatze/planwright/issues/141)) ([8b2d932](https://github.com/inkatze/planwright/commit/8b2d9327ec064ebefcb898850c6851133e282001))
* **output-hygiene:** organic completion-annotation stamping (Task 7) ([#136](https://github.com/inkatze/planwright/issues/136)) ([9b1023f](https://github.com/inkatze/planwright/commit/9b1023f680c86db5ae14a31b3468dfd759123a07))
* **release:** publish + comparator scripts, config knobs, tests (Task 4) ([#140](https://github.com/inkatze/planwright/issues/140)) ([3cb3861](https://github.com/inkatze/planwright/commit/3cb38616fa0c72e32ed2476b08a6b0e964caaa0c))
* **release:** release-please PR-only config + adopter template (Task 5) ([#142](https://github.com/inkatze/planwright/issues/142)) ([cff8a76](https://github.com/inkatze/planwright/commit/cff8a762edb9497661f05e01a14dbbe12cb4dc65))
* **scripts:** reference-integrity lint for doctrine cross-tree links ([#132](https://github.com/inkatze/planwright/issues/132)) ([1954cf9](https://github.com/inkatze/planwright/commit/1954cf9c868b0b642851f17b4e4c1b8481cdfe2d))
* **skills:** wire autopilot-reflex altitude gate into spec-draft + spec-kickoff (Task 8) ([#143](https://github.com/inkatze/planwright/issues/143)) ([58d67dd](https://github.com/inkatze/planwright/commit/58d67dda18a167aaed9a97a8357335c64109bf9e))
* **spec:** observation-recording kickoff sign-off ([#128](https://github.com/inkatze/planwright/issues/128)) ([1af51af](https://github.com/inkatze/planwright/commit/1af51afcad2f1c359239305a735c16515e3a0463))
* **spec:** prompt-hygiene kickoff sign-off ([#130](https://github.com/inkatze/planwright/issues/130)) ([1993673](https://github.com/inkatze/planwright/commit/19936738107ac6bab85c58143b2ceec12ce63bac))
