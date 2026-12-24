# Phase 39: figures that match macOS

Asked by the maintainer on 2026-12-24: are the menu bar monitor's figures right, and is the processor temperature
sometimes too low? It was, and so were others. Every figure was then put next to macOS's own, on an M4 Pro with 24 GB
and macOS 27.2.

## What was wrong

| Figure | Showed | macOS says | Cause | Now |
|---|---|---|---|---|
| Processor temperature, all cores busy | about 50° average, 59° highest | hottest core about 108° | The sensors read (`PMU tdie`) are around the chip, not in the cores | The controller's own hottest-core figure, `TCMb` |
| Memory by app | 10 to 50% off; one service 470 MB instead of 39 | the footprint | Resident memory counts shared pages and misses compressed ones | The footprint, from the kernel, and from `top` for other accounts' processes |
| macOS's own processes (300 of 950) | missing from every list | WindowServer alone uses 1 GB | `proc_name` answers only for this account's processes | Named by the last part of their path; the two agree for every process that has both, but for names `proc_name` cuts at 31 characters, which come from the path too |
| Memory used | about 0.7 GB too low | Activity Monitor's Memory Used | App + wired + compressed leaves out what macOS sets aside | Total − free − cached files on disk |
| Memory amounts | "25.77 GB" installed | 24 GB | Counted in 1,000s | Counted in 1,024s, as macOS does; disks and traffic stay in 1,000s |
| Traffic since startup | 2.2 GB down, 2.1 up | 28.0 and 10.7 GB | macOS cuts these counters to 32 bits for apps in `NET_RT_IFLIST2`, so they start again every 4 GB | The kernel's record per interface (`IFMIB_IFDATA`), as `netstat` |
| Battery capacity | 96% | 98% | Full charge ÷ design charge isn't how macOS counts it | macOS's own figure, from `system_profiler` |
| Battery condition | always "Normal" | whatever macOS says | The key read no longer exists | The same source; the row is left out when macOS doesn't say |
| Free space on exFAT and network drives | full | the real free space | The "for important files" figure is 0 there | The plain figure when the other is 0 |

## How it was checked

- **Memory.** Used, app, wired, compressed and cached files equal Activity Monitor's window in both decimals (15.60,
  7.31, 3.41, 4.01 and 6.65 GB) read at the same moment. The formula was found from five readings of that window and the
  kernel's counters around them, two of them with a test program holding memory. Memory by app equals `top` for the
  twelve biggest processes, give or take what they changed in the second between.
- **Traffic.** Equal to `netstat -ibn` to the byte; a test compares them.
- **Processor load, load average, uptime, swap, charge, cycles, adapter.** Compared with `top`, `uptime`,
  `sysctl`, `pmset` and `system_profiler`: these were right already.
- **Temperature.** See below: the one figure macOS has no public number for.

## The processor's temperature

macOS shows no processor temperature anywhere and Apple doesn't document the sensors, so this can be shown to be
consistent, not proven against Apple.

- The controller has a value per core sensor (`Tp…` keys), the same plus a fixed 5.5 to 9.2°, and an estimated peak.
  `TCMb` equals the highest of the second group: within 0.05° in 216 of 264 samples, otherwise above it, never below. It ran
  from 46° to 73° with a few cores busy and to 108° with all twelve. The estimated peak (`TCMz`, up to 115°) isn't
  shown. The plain core sensors read those 5.5 to 9.2° lower; which of the two is closer to the silicon isn't
  documented, and Dustbunny follows the figure the controller itself combines.
- Published lists of these keys from M1 to M6 Macs have `TCMb` on every generation (one M1 Ultra list lacks it), and
  it's exactly the hottest core key in those for M1 Pro, M1 Max, M2, M2 Pro and M4.
- **40.0 is a stand-in.** The core keys read exactly 40.0 while their cores sleep. Two lists have `TCMb` at exactly 40.0
  with cores at 30 to 34°. So exactly 40.0 shows as "Under 40°C".
- A Mac without the key shows the old sensors' average, in the Processor window only, as "Around the chip" with a note
  that the cores are hotter.
- Colours and "it's running hot" follow macOS's own thermal state, not a number of degrees: 108° under full load is
  normal for this chip, and macOS called it nominal.

## Cost and limits

- `top` runs only for the Memory window (at most every 10 seconds, about 0.4 s of processor time) and for the usage
  history (at most every 10 minutes). It's Apple's program, the one that may read other accounts' processes;
  Dustbunny itself still asks for no rights. `system_profiler` runs at most once an hour, and only while a window is
  open.
- When `top` fails, the last figures stay for up to twice as long, and it's asked again within a minute.
- A process of another account that `top` hasn't listed yet has no figure and is left out of the memory list until it has.
- Usage history saved before this change has the old memory figures, without macOS's own processes, until it's a day old.

`DUSTBUNNY_REAL_FIGURES=1 swift test --filter RealFiguresTests` prints every figure, to compare again on another Mac or
macOS. `sensor-probe` prints the temperatures.
