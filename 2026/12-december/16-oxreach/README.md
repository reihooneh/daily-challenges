# Oxreach

**Will the oxygen reach the last bed?**

Oxreach models a hospital's piped oxygen from the liquid tank to the furthest ward. It works out how many more patients the pipes can really carry, where to put them, how likely a bed is to run short, and what to build so that it doesn't.

## The problem

In the winter of 2020 and 2021 hospitals ran short of oxygen while their tanks were full. High-flow nasal oxygen and CPAP can each use 30 to 75 litres a minute for one patient. A 28-bed ward's pipe is designed for about 50 litres a minute in total, for all 28 beds together.

- England's safety investigator, HSSIB, [looked into one such failure](https://www.hssib.org.uk/patient-safety-investigations/oxygen-issues-during-covid-19-pandemic/investigation-report/). A high dependency unit had been fed from the end of an existing ward's pipe. Under test, its pressure fell from 4.2 to 3.1 bar in about ten seconds. The hospital declared a major incident that lasted seven days and cancelled at least 40 operations. **The hospital as a whole never used more than 56 % of its oxygen capacity.**
- [NHS engineering guidance](https://www.england.nhs.uk/wp-content/uploads/2021/11/C0871_Performance-of-healthcare-cryogenic-liquid-oxygen-systems_18112021.pdf) describes the second trap: vaporisers ice up when run hard, so the rating on the plate doesn't last.
- The third trap is that the oxygen patients don't absorb stays in the room, and above about 23.5 % cloth and hair burn far more easily. Hospitals treating COVID patients got [safety alerts](https://content.govdelivery.com/attachments/UKMHRA/2020/11/19/file_attachments/1606168/CAS%20Alert%20-%20Oxygen.pdf) about it.

**What current practice gets wrong.** The quick check is "total use against plant capacity", or one ward at a time against its design flow. Neither sees that wards share pipes. Free tools I could find either size a single pipe or count cylinders and concentrators. General gas-network packages exist, but they are commercial and don't know about patients, beds, ice or fire risk.

**What Oxreach does that's new.** It treats "how many patients, and where" as an optimisation over the real pipe network, and proves the answer on ordinary branching networks. The same model learns the true state of old pipes from load tests, estimates rare failures, and says which test to do next. I found no open tool or paper that does this for hospital oxygen.

## What it does

| Command | The question it answers |
|---|---|
| `pressures` | What is the pressure at every ward now, and which pipes are losing it? |
| `surge` | How many more patients can each ward take alone, and the whole hospital at once? |
| `place N` | Where should N new patients go so the weakest bed keeps the most pressure? |
| `outages` | What happens if any one pipe or plant fails? |
| `calibrate` | What do load tests say about the real pipes, and which reading looks wrong? |
| `nexttest` | Which load test would teach us most, and is it safe to run today? |
| `risk` | How likely is a bed to drop below the limit, and what usually causes it? |
| `ice` | How long do the vaporiser and the tank last? |
| `rooms` | Is oxygen building up in the ward air? |
| `upgrade` | Which works buy the most patients for the money? |
| `report` | All of it on one page. |

`validate` and `bench` rerun the numbers below.

## Example

`examples/harrow-vale.oxn` is a made-up district hospital with a high dependency unit on the end of Ward 4's pipe. The plant is only 24 % busy:

```
$ ./oxreach surge examples/harrow-vale.oxn
Harrow Vale General (fictional)
Room for more patients (pipes as calibrated from load tests)

Extra high-flow patients (60 L/min each)

ward                      free beds  alone       stopped by
Ward 1 Medical                   21  10          pressure
Ward 2 Surgical                  23  8           pressure
Theatres                          5  0           staff
Intensive care                    5  3           staff
Ward 3 Respiratory               12  6           pressure
Ward 4 Elderly care              21  4           pressure
High dependency                   4  1           pressure
Ward 5 Cardiac                   21  8           pressure
Ward 6 Stroke                    21  7           room air

Whole hospital: 32 extra high-flow patients at once (proven best for this network).
The wards' own limits add up to 47. They can't all be used together.
Plant vie is counted at 2631 of its rated 3000 L/min, because ice limits it.
```

There are 133 free beds on those wards, and oxygen for 32 of them. The high dependency unit has four free beds and can fill one.

```
$ ./oxreach calibrate examples/harrow-vale.oxn
pipe                  friction   95% range        learned
to-w1                    0.84x   0.61x to 1.15x     36% ####........
to-w3                    1.08x   0.93x to 1.27x     68% ########....
to-w4                    0.95x   0.71x to 1.28x     39% #####.......
to-hdu                   1.42x   1.19x to 1.69x     65% ########....
to-w6                    1.06x   0.86x to 1.30x     57% #######.....
vie                      -1.8 kPa set point, +- 2.1
```

Those six load tests were simulated from a hidden truth in which that pipe has 1.45 times the drawn friction and the plant is set 2.1 kPa low. Oxreach found both.

[`examples/harrow-vale-report.html`](examples/harrow-vale-report.html) is the full report. [`examples/ringed.oxn`](examples/ringed.oxn) is a second hospital with a ring main and a reserve plant.

## Does it work?

Everything here comes from `make test` or `./oxreach validate`, with fixed seeds.

**Pipe friction, against a published table.** ASHE's [medical gas sizing guide](https://www.ashe.org/system/files/media/file/2020/04/MedGasSizing-updated.pdf) lists pressure losses for air in copper pipe. Over 34 cells, five pipe sizes and 100 to 5,000 L/min, the mean error is **1.1 %** and the worst 2.2 %. One column needed a decision: the table's 1/2" figures sit a steady 15 % above what a Type L bore gives, and match a Type K bore, so they are checked against that.

**The surge optimiser, against trying everything.** On 120 random small hospitals every possible placement was solved. Oxreach found the same maximum **120 out of 120** times, and the best placement for a fixed number of patients every time. 72 were branching networks, where it also proves the answer. 48 had rings, where it doesn't claim to.

**Against what people do now.** On 300 random hospitals with pipes sized to design-guide flows:

| Way of placing high-flow patients | Patients fitted, share of the best plan (median, middle half) |
|---|---|
| Take turns round the wards until a bed goes low | 77 % (67 to 85 %) |
| Same, but undo that patient, skip the ward and carry on | 83 % (74 to 90 %) |
| Oxreach | 100 % |

The simple approach hit a low bed too early in 292 of the 300. The plant was still within its rating in **all 292**. These are synthetic hospitals, so treat the percentages as a guide to the size of the effect, not a survey of real ones.

**Calibration.** Over 80 simulated hospitals with 16 noisy load tests each, the 95 % intervals held the true value **94.6 %** of the time (1,619 values). When one gauge in 18 was misread by 12 kPa, the tool named the right reading in 17 of 20 cases.

**Rare failures.** Against an exact answer of 3.17 in 100,000, the mean of 300 runs was 2.5 % high. On a hospital network, next to plain simulation with 200,000 solves:

| Limit (kPa) | Oxreach (95 % interval) | solves | Plain simulation |
|---|---|---|---|
| 400 | 1.26 % (1.1 to 1.4) | 15,200 | 1.10 % ± 0.05 |
| 396 | 0.171 % (0.13 to 0.22) | 23,300 | 0.151 % ± 0.017 |
| 392 | 0.027 % (0.024 to 0.030) | 29,600 | 0.025 % ± 0.007 |
| 388 | 0.0069 % (0.0052 to 0.0092) | 35,900 | 0.0040 % ± 0.0028 |

**Vaporiser ice is the weakest part.** The maths is checked (dry case against a closed form to 1e-9, 1.5 % change on a grid 25 times finer), but the heat transfer coefficients are typical textbook values. No measured icing data was available to test against. Use the maker's derating curve if you have one.

## Speed

`./oxreach bench` on one core of a cloud machine:

| Wards | Nodes | Pipes | One network solve | Full surge search | All single failures |
|---|---|---|---|---|---|
| 6 | 15 | 15 | 19 µs | 5 ms | 0.3 ms |
| 12 | 28 | 31 | 52 µs | 24 ms | 1.6 ms |
| 24 | 55 | 63 | 111 µs | 0.5 s | 7 ms |
| 40 | 91 | 106 | 195 µs | 1.2 s | 21 ms |

At 24 wards and up the search may stop at its limit before closing the gap. It then prints the best plan found and the most that could be possible. In tests that gap was one to three patients.

## Run and test

You need a C11 compiler, `make` and a POSIX system. There are no libraries to install.

```
make                                   # builds ./oxreach
./oxreach --help
./oxreach surge examples/harrow-vale.oxn
./oxreach place 20 examples/harrow-vale.oxn --therapy cpap
./oxreach report examples/harrow-vale.oxn -o report.html
make test                              # about 2 minutes, under AddressSanitizer and UBSan
make lint                              # clang-tidy and gcc -fanalyzer
```

A hospital is a plain text file, one statement per line. The two examples use every statement:

```
node level2 height 8
source vie at plant set 415 capacity 3000 droop 8 tank 10000 level 0.62
pipe to-w4 level2 w4 bore 13.6 length 42 fittings 9
ward w4 "Ward 4 Elderly care" at w4 beds 28 volume 900 ach 1.5
patients w4 nasal 6 mask 1
loadtest draw w4 100 read w4 400 sd 1.5
```

Flows are in normal litres a minute, pressures in kPa on the gauge, bores in mm (inside), lengths in metres. `fittings` is the extra length that bends and valves are worth. The default limit of 370 kPa is where NHS load tests stop.

## Report style

**Bento Grid**: rounded tiles of different sizes on a soft grey-green page, one question per tile, the biggest answer in the biggest tile. It follows the reader's light or dark setting. The typeface is Manrope, embedded from `assets/` under the SIL Open Font License. Checked at 375, 768 and 1280 px with no overlap and no sideways page scroll (wide tables scroll inside their tile).

## Security

- **Input.** Only regular files up to 1 MB are read, so a FIFO, device or directory is refused instead of hanging the program. Text must be plain ASCII. Every number has a range, every count has a cap (400 nodes, 600 pipes, 40 wards, 10 options), duplicate names and unknown words are errors, and `nan`, `inf` and hex numbers are rejected.
- **Memory.** Models live in fixed-size tables. The test suite runs under AddressSanitizer and UndefinedBehaviorSanitizer, including 20,000 randomly damaged files. The code builds warning-free with `-Wall -Wextra -Wconversion -Wshadow -Werror` and passes clang-tidy's analyser and `gcc -fanalyzer` (on the parser, network, surge and report files).
- **Time.** Every loop has a limit. The upgrade search stops after two minutes of processor time and says so.
- **Output.** The report has no JavaScript and loads nothing. Its Content-Security-Policy allows only the stylesheet whose SHA-256 it carries. All text from the file is escaped. Reports are created readable by you alone, and never written through a symlink or into a device.
- **No** network access, shell calls, temporary files or third-party code.
- **Known limits.** No software is completely secure. Only the final part of an output path is checked for symlinks. A hospital's pipe layout is sensitive, so keep the files private.

## Please read before using it on a real hospital

This is a planning aid, not a certified medical gas design tool. It doesn't replace load tests, pressure alarms or the judgement of the hospital's authorised medical gas staff. It models steady flow, so it won't show a pressure swing that lasts seconds. It assumes the drawing is right about what connects to what.

See [HOW-IT-WORKS.md](HOW-IT-WORKS.md) for the design, the maths and the references.
