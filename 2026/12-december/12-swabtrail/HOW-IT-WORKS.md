# How Swabtrail works

## Architecture

```mermaid
flowchart LR
    CSV[ward record CSV] --> D[data.rs<br/>parse, validate, index by day]
    D --> F[fit.rs<br/>Nelder–Mead MLE, information,<br/>profile likelihood]
    F <--> E[exact.rs<br/>subset forward–backward<br/>≤ 14 patients]
    F <--> A[filter.rs<br/>assumed-density filter,<br/>mean-field attribution]
    F --> P[policy.rs<br/>R_A, replays, ranking & selection]
    F --> S[scan.rs<br/>outbreak scan + bootstrap]
    M[model.rs<br/>model, policies, simulator] --> P
    M --> S
    M --> V[validate.rs<br/>simulation study, bench]
    E --> R[report.rs<br/>tables, timeline, HTML + CSP]
    A --> R
    P --> R
    S --> R
    R --> OUT[terminal / report.html]
```

## File tour

| File | What it holds |
|---|---|
| `src/data.rs` | The input format, every validation rule and limit, ISO-date arithmetic (Hinnant's civil-day algorithms), and the per-day index (who is present, admitted, leaving, swabbed) |
| `src/model.rs` | Parameters, the colonisation-pressure model, screening policies and their parser, the simulator with keyed (common) random numbers, and the synthetic census |
| `src/exact.rs` | The exact forward–backward algorithm over subsets of the patients on the ward, and a brute-force enumerator of complete histories used to check it |
| `src/filter.rs` | The assumed-density filter, mean-field and exact attribution, and the 48-hour rule |
| `src/fit.rs` | Parameter transforms, Nelder–Mead, observed information and Wald intervals, profile-likelihood intervals and curves |
| `src/policy.rs` | The ward reproduction number, parameter draws, policy replays and the ranking-and-selection planner |
| `src/scan.rs` | The likelihood-ratio scan over recent windows and its parametric bootstrap |
| `src/report.rs` | Text tables, the terminal timeline, and the HTML report with SVG figures |
| `src/numeric.rs` | logit/expit, log-gamma, incomplete beta, Student-t quantiles, small matrix inverse and Cholesky, xoshiro256** and a keyed uniform generator |
| `src/sha256.rs` | SHA-256 and base64, to pin the stylesheet in the CSP |
| `src/validate.rs` | The validation study and the benchmarks |
| `src/main.rs` | The command line: argument parsing with range checks, the shared analysis, safe report writing |
| `tests/inference.rs` | Exactness, accuracy and recovery tests |
| `tests/hostile.rs` | Fuzzing, limits, malicious paths and options, and the locked-down report |

## The model

Time runs in days. A patient is on the ward from their admission day to their
discharge day inclusive. Each day, in order:

1. **Arrivals.** A new patient is already colonised with probability φ.
2. **Swabs.** A swab of a colonised patient is positive with probability
   *s* (sensitivity); a swab of an uncolonised patient is negative.
3. **Transmission.** The colonisation pressure is
   P = Σ (colonised patients), counting a patient as 1, or as 1 − ρ once a
   positive swab (on an earlier day) has put them under contact precautions.
   Every uncolonised patient who stays until tomorrow becomes colonised with
   probability 1 − exp(−(α + βP)).
4. **Departures.** Patients whose discharge day it is leave.

Colonisation then lasts for the rest of the stay. α is the background rate
(staff, equipment, the environment, the patient's own flora), β the rate per
carrier, φ importation. This is the daily discrete-time version of the
models of Cooper, Medley & Scott (1999), Forrester, Pettitt & Gibson (2007)
and Kypraios et al. (2010).

## Exact inference: a hidden Markov model over subsets

The hidden state on day *t* is the set of currently present patients who are
colonised: a bitmask over at most 14 patients, so at most 16,384 states. The
forward algorithm (Rabiner 1989) carries the probability of every state given
the swabs so far:

* an arrival doubles the vector (bit = 1 with probability φ);
* a swab multiplies each state by *s*, 1 − *s*, 0 or 1;
* the vector is normalised; the log of the normaliser adds to the
  log-likelihood (this also stops underflow);
* transmission: from state *m* with pressure P(*m*), each susceptible stayer
  joins independently with probability *q*, so the new state is *m* ∪ *a* for
  every sub-mask *a* of the susceptible stayers *r*, with probability
  q^|a| (1 − q)^(|r| − |a|). Enumerating sub-masks with `a = (a − 1) & r`
  visits each (*m*, *a*) pair once: Σₘ 2^(n − |m|) = 3ⁿ per day;
* leaving patients' bits are summed out and the remaining bits compacted.

Pressures for every mask are built in O(2ⁿ) by the recurrence
P(m) = P(m without its lowest bit) + w(lowest bit).

**Smoothing** runs the same operators backwards, each one transposed
(emission is diagonal; an arrival's transpose mixes the two halves; leaving
copies; transmission accumulates `b[from] += pr · b[to]`). The product of the
forward and backward messages gives P(patient *i* colonised on day *t* | all
swabs). P(imported) is that probability on the admission day, and the
day-to-day increases are the acquisition-day distribution.

Both passes are checked against `brute_force`, which enumerates every
patient's onset (imported / acquired on day *d* / never) and multiplies out
the probability of each complete history.

## Scalable inference: assumed-density filtering

For larger wards Swabtrail keeps only one number per patient, mᵢ = P(colonised).
The trick that makes this cheap: if the other patients are independent
Bernoulli variables, the expected escape probability factorises,

  E[e^{−βP}] = Πⱼ E[e^{−βwⱼXⱼ}] = Πⱼ (1 − mⱼ(1 − e^{−βwⱼ})),

so with prefix sums of logs each patient's acquisition probability costs O(1)
and a day costs O(n). After each day the true joint belief is projected back
onto a product of marginals: this is the Boyen–Koller (1998) assumed-density
filter. Swabs update each patient's own marginal by Bayes' rule, and the
likelihood is the product of the predictive probabilities of the swabs.
`ln(1 − m(1 − e^{−h}))` is computed with `exp_m1` and `ln_1p` so tiny hazards
keep full precision.

**Mean-field attribution.** Each patient's onset is computed exactly given the
pressure from everyone else's current daily marginals (one small sum over
*imported / acquired on day d / never*). The patient's new marginals replace
the old ones in the daily pressure sums, and sweeps repeat until nothing
changes by more than 10⁻⁷ — coordinate ascent to a mean-field fixed point
(Bishop 2006, ch. 10).

## Fitting and uncertainty

* Parameters are searched in unconstrained coordinates logit φ, ln α, ln β,
  logit *s*, inside a box, with a quadratic wall outside it.
* **Nelder–Mead** (Nelder & Mead 1965; Lagarias et al. 1998 coefficients) from
  three starts, then a polishing restart. No gradients are needed, which keeps
  the exact and approximate engines interchangeable.
* **Wald intervals** come from a central-difference Hessian of the negative
  log-likelihood (the observed information), inverted by Gauss–Jordan.
* **Profile-likelihood intervals** (Venzon & Moolgavkar 1988) for β and α: fix
  the parameter, re-optimise the others, and find where the log-likelihood
  has dropped by 1.92 (half the 95% χ²₁ quantile, by Wilks' theorem) with an
  expanding search then bisection. They behave far better than Wald intervals
  near a boundary — α is often "effectively zero", and its profile still gives
  an honest upper bound.
* Parameter **draws** for what-ifs come from the normal approximation in the
  transformed coordinates, sampled through a Cholesky factor.

## Ward reproduction number

R_A (Cooper et al. 1999) is the expected number of acquisitions caused directly
by one colonised admission on an otherwise uncolonised ward. With N̄ the mean
census, a stay of L days and swabs on the policy's days, the carrier is
unrecognised on day d with probability (1 − s)^(swabs before d), so

  R_A = E_L[ Σ_{d<L} (N̄ − 1) · ( pᵤ(d)(1 − e^{−β}) + (1 − pᵤ(d))(1 − e^{−β(1−ρ)}) ) ],

averaged over the ward's own lengths of stay. A Monte Carlo of single carriers
agrees to within its error bar.

## Policy replays and ranking and selection

A replay keeps the real admissions and discharges and simulates colonisation,
swabs and isolation under a policy. Every random event is drawn from a hash of
(seed, patient, day, stream) instead of a running generator, so two policies
replayed with the same seed see *exactly* the same arrivals and the same luck:
perfect common random numbers. Differences between policies then have much
smaller variance — and a policy that swabs without isolating gives literally
the same acquisitions as no swabbing at all, which is a test.

`plan` is a two-stage procedure for picking the cheapest of 22 policies:

1. **Screening** (Nelson, Swann, Goldsman & Song 2001): run n₀ paired
   replications of every policy; drop policy *i* if some *j* beats it by more
   than (W_ij − δ)⁺, where W_ij is a Bonferroni-adjusted *t* multiple of the
   standard error of the paired differences and δ is the indifference zone.
2. **Selection**: top survivors up to n = ⌈(t·S/δ)²⌉ replications (sized in the
   style of Nelson & Matejcik 1995 with a Bonferroni *t* constant instead of
   Rinott's), then report multiple-comparisons-with-the-best intervals (Hsu
   1984) for each survivor's cost minus the best of the others.

## Outbreak scan

For each window start *w* (weekly, with at least 21 days before and 14 after),
the alternative multiplies β by γ ≥ 1 from *w* to the end; γ is fitted by
golden-section search and the evidence is 2·log LR. The statistic is the
maximum over windows. Because it is a maximum, it is not χ²-distributed, so
the p-value comes from a **parametric bootstrap** (Davison & Hinkley 1997), in
the spirit of Kulldorff's (1997) scan statistic: simulate the same census with
the same swab days under the fitted no-outbreak model, refit, rescan, and
count how often the simulated maximum beats the observed one.

## Rust features used, simply

* **Ownership without garbage collection**: the big state vectors are plain
  `Vec<f64>` replaced day by day; nothing is shared mutably, so there are no
  data races and no `unsafe`.
* **Closures with captured state** (`for_each_transition(p, op, |from, to, pr| …)`)
  let the forward and backward passes share one enumeration of transitions.
* **Enums for meaning**: `Engine::{Exact, Adf}`, `Onset::{Imported, Acquired(day), Never}`,
  `Swabbing::{Policy, Replay}` make illegal states unrepresentable.
* **`let … else`** for early returns while parsing, and `Result` everywhere
  input can be wrong; the binary maps every error to a message and a non-zero
  exit code, never a panic.
* **Integration tests** in `tests/` run the real binary through
  `env!("CARGO_BIN_EXE_swabtrail")`.

## Trade-offs

* **Exact vs approximate.** The exact engine is the gold standard but grows as
  3ⁿ; above 8 patients at once the default switches to the filter, which is
  ~2000× faster at 12 beds and whose estimates stayed inside the exact 95%
  confidence region in every refit tested. Attribution by mean field is close
  on average (mean error 0.007) but can be off by up to ~0.17 for an individual
  patient when transmission is strong; small wards get the exact answer.
* **Maximum likelihood vs Bayesian MCMC.** MCMC with data augmentation is the
  research standard and gives full posteriors, but it is slow and needs
  convergence checks a ward team cannot do. Profile likelihood gives honest
  intervals in seconds, deterministically.
* **Fixed sensitivity and isolation effect.** Both are weakly identified from
  routine data, so they are inputs (with `--estimate-sens` when swabs are
  repeated). The README asks users to try a range.
* **Well-mixed ward.** Bays, cohorts and staff assignment matter; modelling them
  needs data most wards do not record.

## Interview questions

1. **Why can't you just count positives after 48 hours?** Because swabs are
   imperfect and swabbing is sparse. A falsely negative admission swab turns an
   imported carrier into a "hospital-onset" case, and carriers discharged
   before a repeat swab are never counted. A model with a sensitivity term and
   hidden colonisation corrects both; in the validation it cut the error in the
   number of ward acquisitions from 12.5 to 4.0.
2. **Why is the exact algorithm O(3ⁿ) and not O(4ⁿ)?** A transition only adds
   patients, so from state *m* the only targets are *m* ∪ *a* with *a* a subset
   of the susceptible stayers. Summing 2^(n−|m|) over all *m* gives 3ⁿ by the
   binomial theorem.
3. **What does the assumed-density filter lose?** Correlations. If patient A
   turns positive, the exact model raises the chance that A's neighbours were
   carriers too (one of them may have been the source); the product
   approximation cannot. The likelihood error was about 0.003 per swab.
4. **Why profile intervals instead of Wald?** The background rate is often
   estimated at the edge of its range, where the likelihood is flat and
   asymmetric; Wald intervals are symmetric on a transformed scale and can be
   meaningless there. Profiling follows the actual likelihood.
5. **Why hash-based random numbers?** So every policy sees the same random
   events. Paired comparisons then have far lower variance, the planner needs
   fewer replications, and equalities that should hold exactly do hold exactly.

## Extension ideas

1. **Genomic data.** Many hospitals now sequence isolates; a SNP distance
   between two carriers is strong evidence for or against direct transmission
   and could enter the likelihood as an extra emission.
2. **Bays and staff.** Replace the single pressure with a contact structure
   (bays, cohorted nursing, shared equipment) and estimate within- vs
   between-bay transmission.
3. **Several wards and transfers.** Link wards through patient transfers, with
   carriers carrying their colonisation state, to find which ward seeds the
   others.

## References

* Cooper BS, Medley GF, Scott GM. Preliminary analysis of the transmission dynamics of nosocomial infections: stochastic and management effects. *J Hosp Infect* 1999;43:131–147.
* Forrester ML, Pettitt AN, Gibson GJ. Bayesian inference of hospital-acquired infectious diseases and control measures given imperfect surveillance data. *Biostatistics* 2007;8:383–401.
* Kypraios T, O'Neill PD, Huang SS, Rifas-Shiman SL, Cooper BS. Assessing the role of undetected colonization and isolation precautions in reducing methicillin-resistant *Staphylococcus aureus* transmission in intensive care units. *BMC Infect Dis* 2010;10:29.
* Worby CJ, Jeyaratnam D, Robotham JV, et al. Estimating the effectiveness of isolation and decolonization measures in reducing transmission of MRSA in hospital general wards. *Am J Epidemiol* 2013;177:1306–1313.
* Rabiner LR. A tutorial on hidden Markov models and selected applications in speech recognition. *Proc IEEE* 1989;77:257–286.
* Boyen X, Koller D. Tractable inference for complex stochastic processes. *UAI* 1998.
* Bishop CM. *Pattern Recognition and Machine Learning*, ch. 10. Springer, 2006.
* Nelder JA, Mead R. A simplex method for function minimization. *Comput J* 1965;7:308–313; Lagarias JC et al. Convergence properties of the Nelder–Mead simplex method in low dimensions. *SIAM J Optim* 1998;9:112–147.
* Venzon DJ, Moolgavkar SH. A method for computing profile-likelihood-based confidence intervals. *Appl Stat* 1988;37:87–94.
* Nelson BL, Swann J, Goldsman D, Song W. Simple procedures for selecting the best simulated system when the number of alternatives is large. *Oper Res* 2001;49:950–963.
* Nelson BL, Matejcik FJ. Using common random numbers for indifference-zone selection and multiple comparisons in simulation. *Manage Sci* 1995;41:1935–1945.
* Hsu JC. Constrained simultaneous confidence intervals for multiple comparisons with the best. *Ann Stat* 1984;12:1136–1144.
* Kulldorff M. A spatial scan statistic. *Commun Stat Theory Methods* 1997;26:1481–1496.
* Davison AC, Hinkley DV. *Bootstrap Methods and Their Application*. Cambridge University Press, 1997.
* Antimicrobial Resistance Collaborators. Global burden of bacterial antimicrobial resistance in 2019. *Lancet* 2022;399:629–655.
* Press WH et al. *Numerical Recipes*, 3rd ed., §6.1 and §6.4 (log-gamma, incomplete beta). Cambridge, 2007.
* Blackman D, Vigna S. Scrambled linear pseudorandom number generators. 2018 (xoshiro256**).
* NIST FIPS 180-4, *Secure Hash Standard* (SHA-256).
