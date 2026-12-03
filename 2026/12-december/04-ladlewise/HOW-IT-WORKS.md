# How Ladlewise works

Ladlewise answers one practical question ("when should I throw water, and how much?") by joining four pieces: a physical model of a sauna and the person in it, ODE solvers that integrate it accurately, an optimiser that searches ladle schedules, and an uncertainty layer that says how far to trust the answer.

## Architecture

```mermaid
flowchart LR
    INI[sauna.ini] --> CFG[Config<br/>strict reader, ranges]
    CFG --> MODEL[Model<br/>room + Gagge bather<br/>13 ODE states]
    MODEL --> SESS[Session<br/>thermostat events, ladles,<br/>metrics, energy books]
    SOLV[Driver<br/>TR-BDF2 / Dormand-Prince<br/>adaptive, event bisection] --> SESS
    SESS --> PLAN[Planner<br/>CMA-ES ladle search,<br/>bisection heater sizing]
    SESS --> SENS[Sensitivity<br/>Latin hypercube bands,<br/>Sobol' indices + bootstrap]
    PLAN --> OUT[Render<br/>terminal timeline, SVG]
    SENS --> OUT
    SESS --> OUT
    CLI[CLI<br/>typed options, budget] --> SESS
    CLI --> PLAN
    CLI --> SENS
```

A run goes like this: the CLI reads and validates the config. `Session.preheat` integrates the empty room from cold until the bather walks in, switching the heater whenever the thermostat bulb crosses its band. `Session.run` continues with the bather present, adding water at each ladle time, and records the trace and metrics. The planner calls `run` hundreds of times, reusing the preheated state; the sensitivity layer calls whole runs with perturbed inputs.

## File tour

| File | Role |
|---|---|
| `psychro.rb` | Saturation vapour pressure (Hyland-Wexler), humidity ratio, dew point by bisection, vapour enthalpy |
| `config.rb` | INI reader: fixed schema of sections, keys, defaults and ranges; ladle lists; cross-checks; range-checked `with` overrides |
| `linalg.rb` | LU factorisation with partial pivoting; cyclic Jacobi eigen-decomposition (for CMA-ES) |
| `integrators.rb` | `TRBDF2`, `DOPRI5`, and the `Driver` (error control, step limits, event location) |
| `model.rb` | The right-hand side: room energy and vapour balances, stones, panelling, ventilation, thermostat bulb, Gagge two-node body, burn integral |
| `session.rb` | Preheat, ladles, thermostat switching, `auto` solver fallback, metrics, the energy-book check |
| `cmaes.rb` | CMA-ES with rank-one and rank-μ updates and step-size adaptation |
| `planner.rb` | Ladle encoding, objective with penalties, CMA-ES restarts, grid reference, heater sizing |
| `sensitivity.rb` | Latin hypercube, spread bands, Saltelli/Jansen Sobol' estimators with bootstrap |
| `render.rb` | Terminal timeline with felt-heat bars, summary, three-panel SVG |
| `bench.rb`, `cli.rb` | Benchmark and command line |

## Key concepts, simply

**Löyly and the bite.** Water on 200 °C stones flashes to steam in seconds. The room's air now carries more water vapour, so its **dew point** rises. Skin sits at about 40 °C. If the dew point passes that, vapour condenses on your skin like on a cold glass, and every gram releases about 2.4 kJ into you. That is why a ladle feels hotter even though the thermometer barely moves.

**Felt heat.** Ladlewise measures what you feel as the heat flux into the skin from the room: convection + radiation + evaporation (negative when steam condenses), in W/m². The planner keeps this inside a band you choose.

**Energy books.** The room's air is stored as *total enthalpy* (dry air plus vapour) rather than temperature. Every watt that leaves one part of the model enters another or is counted as a loss, so "stored + lost + given to the bather − supplied" must stay constant. Runge-Kutta methods and TR-BDF2 preserve linear invariants exactly, so any drift beyond round-off would mean a bookkeeping bug. Every run prints this residual (about 1e-15).

**Ruby features used.** `Struct` for small records, lambdas as the ODE right-hand side and event functions, `module_function` for stateless numeric modules, frozen nested hashes for the schema, `Process.clock_gettime(CLOCK_MONOTONIC)` for budgets that ignore wall-clock changes, and `File::NOFOLLOW` for safe writes. Only the standard library is used.

## The maths

### Room (13 ODE states)

With air enthalpy H, vapour mass m_v, stones T_s, panelling T_p and water on the stones m_w:

- Air temperature: `T_a = (H − m_v L0) / (m_da c_pa + m_v c_pv)`
- `dH/dt = f_d P + UA_s (T_s − T_a) + h_p A (T_p − T_a) + ṁ_boil h_v(T_a) − ṁ_vent (c_pa T_a + W h_v(T_a)) + ṁ_vent (c_pa T_o + W_o h_v(T_o)) + bather terms`
- `C_s dT_s/dt = (1 − f_d) P − UA_s (T_s − T_a) − ṁ_boil (h_v(T_a) − c_w T_water)`
- `ṁ_boil = m_w / τ · clamp((T_s − 100)/50, 0, 1)`: water flashes in about τ seconds on hot stones, and not at all below 100 °C.
- Temperature at head height and at the thermostat follows a linear vertical gradient. The thermostat bulb lags the air with a 60 s time constant; the heater switches at setpoint ± half the hysteresis.
- Saturation pressure: Hyland & Wexler (1983), as in the ASHRAE Handbook of Fundamentals, valid 0–200 °C.

### Bather: Gagge two-node model

Gagge, Stolwijk & Nishi (1971) and Gagge, Fobelets & Berglund (1986). Core and skin are two lumps whose mass split α depends on skin blood flow:

- Control signals: `WARMC = max(T_cr − 36.8, 0)`, `WARMS = max(T_sk − 33.7, 0)`, `WARMB = max(T_body − 36.49, 0)`
- Skin blood flow `SKBF = (6.3 + 200 WARMC)/(1 + 0.5 COLDS)`, capped at 90 L/(h·m²)
- Sweat `REGSW = 170 WARMB e^(WARMS/10.7)` g/(h·m²)
- Evaporation `E_max = 16.5 h_c (P_sk,sat − P_a)` (Lewis relation). If positive, the skin evaporates `w·E_max` with wetness `w = 0.06 + 0.94 E_rsw/E_max`. If negative, steam **condenses** and E is a heat gain.
- Radiation with a linearised `h_r = 4 ε σ 0.72 T̄³`, against a mean radiant temperature mixing panelling and stones.
- Body surface area: DuBois & DuBois (1916).
- Burn check: Henriques (1947) damage integral `Ω = ∫ P e^(−ΔE/RT) dt` on skin surface temperature, with P = 3.1e98 s⁻¹ and ΔE/R = 75,415 K.

### Solvers

**TR-BDF2** (Bank et al. 1985; Hosea & Shampine 1996). A trapezoidal stage to t + γh, then BDF2 to t + h, with γ = 2 − √2. With that γ both stages share the matrix `I − (γ/2) h J`, so one LU serves the step. It is L-stable: fast modes are damped, not amplified, at any step size. Each stage is solved by simplified Newton; the Jacobian (by finite differences) is reused for up to 8 steps and rebuilt after a Newton failure. Local error is estimated by step doubling: (two half steps − one full step)/3.

**Dormand-Prince 5(4)** (Dormand & Prince 1980): the classical explicit pair with an embedded error estimate, used as the reference and, in `auto`, as the first choice.

**Driver.** Step size `h ← h · clamp(0.9 err^(−1/(p+1)), 0.2, 4)`. Absolute tolerances scale with rtol. At most 600 s steps while preheating and 15 s with a bather (for a detailed trace). After each accepted step the thermostat's event function is checked for a sign change; if it flips, the crossing is found by bisecting the step length (14 halvings) and the heater switches there. "Ready" is the first such cut-out, so it is located to under a second.

**`auto`.** Like LSODA (Petzold 1983) in spirit: run explicit; if one stretch needs more than 4000 steps, stability rather than accuracy is choosing the step, so rerun with TR-BDF2.

### The bug the benchmark caught

The first version clipped the boil rate at zero water: `max(m_w, 0)/τ`. In a stiff barrel sauna at loose tolerance, Dormand-Prince overshot the 1-second decay of the water and drove `m_w` to **−71 ml**. Because the clipped right-hand side was flat there, every stage agreed and the error estimate saw nothing. The model had quietly boiled 71 ml of water that never existed, and core temperature came out 0.27 K too high. My first guess was the thermostat switching at different moments; the event times matched within 4 s, so that wasn't it. Tracing `m_w` showed the overshoot. Making the boil term linear in `m_w` makes an overshoot pull itself back and lets the error estimate see it. The error fell to 0.0015 K, and a regression test keeps it there. The lesson: clipping inside an ODE right-hand side can hide a solver's mistakes from its own error control.

### CMA-ES

Hansen (2016), "The CMA Evolution Strategy: A Tutorial". Each generation samples λ = 4 + ⌊3 ln n⌋ points `x = m + σ B D z`, sorts them by objective, and moves the mean to the weighted best μ = λ/2. It adapts:

- the covariance C, through the rank-one update from the evolution path `p_c` and the rank-μ update from the selected steps;
- the step size σ, by cumulative step-size adaptation: σ grows if the path `p_σ` is longer than a random walk would be (`E‖N(0,I)‖ ≈ √n (1 − 1/(4n) + 1/(21n²))`).

`B` and `D` come from a Jacobi eigen-decomposition of C. Ladles are encoded unconstrained: `time = duration · sigmoid(u)`, `volume = max_ml · sigmoid(v)`. Ladles below 20 ml are dropped, so the search can switch ladles off. Restarts double the population (IPOP; Auger & Hansen 2005).

**Objective** (lower is better):

`J = mean shortfall below the band / lo + mean excess above / hi + 4·Δcore + 20·Δcore² + 4·Δskin + 20·Δskin² + 10·ΔΩ + 1e-3·excess water + 2e-5·water`

where each Δ is the amount over its limit.

### Sizing

Warm-up time falls monotonically as heater power rises, so the smallest adequate heater is found by bisection on [0.5, 40] kW to 0.05 kW. The test checks it against a 0.25 kW scan.

### Uncertainty

Seven inputs are rarely known at home. Each is varied log-uniformly between multipliers of its nominal value: wall U (0.7–1.4), air changes (0.5–2), stone-to-air transfer (0.6–1.6), height gradient (0.7–1.3), skin convection (0.7–1.4), sweat response (0.7–1.3) and steam flash time (0.5–2).

- **Latin hypercube** (McKay, Beckman & Conover 1979): each axis is cut into N strata with one sample per stratum, giving better coverage than plain random sampling at the same N. `spread` reports 5/50/95 % of each metric and per-time bands.
- **Sobol' indices.** Two independent sample matrices A and B, plus k matrices `A_B^(i)` (A with column i from B), for N(k + 2) runs in all.
  - First order (Saltelli et al. 2010): `S_i = mean(f_B (f_ABi − f_A)) / V`
  - Total effect (Jansen 1999): `S_Ti = mean((f_A − f_ABi)²) / (2V)`
  - 90 % intervals come from bootstrapping the rows. Checked against the Ishigami function's analytic indices (Ishigami & Homma 1990).

## Trade-offs

- **Lumped, not CFD.** The room is one well-mixed air volume plus a linear height gradient. Real steam rises in a plume and hits the top bench first. That makes it fast enough to run 500 times, but the spatial detail is gone.
- **Fixed dry-air mass.** The dry air is held at its mass at 70 °C rather than modelling air pushed out as the room expands. That keeps the energy books exact and simple; the error is a few per cent in heat capacity.
- **Uncalibrated physiology.** Gagge's model was fitted to ordinary indoor and warm conditions, not 80 °C saunas. The core rise it predicts falls within published sauna ranges, but individuals differ widely. That is why limits are user-set and `sensitivity` exists.
- **Skin surface temperature** is approximated as mean skin plus felt flux times a thin-layer resistance. The real surface spikes faster during a ladle. The burn integral is therefore a sanity check, not a burn predictor.
- **Explicit solver by default.** Measured, not assumed: Ruby's cost per implicit step outweighs the step savings except in very stiff rooms.

## Interview questions

1. **Why store air enthalpy instead of temperature?** Temperature makes the vapour's heat capacity and latent heat show up as awkward cross-terms, and conservation then depends on algebra being right everywhere. With enthalpy, every flux is added to one state and subtracted from another, so total energy is a linear invariant that RK and TR-BDF2 preserve exactly. One printed number then audits the whole right-hand side.
2. **What makes a problem stiff, and how do you see it in data?** Time scales far apart (here a 1 s steam flash against hour-long wall warming). For an explicit method, stability rather than accuracy caps the step. The signature is a step count that stops falling when you loosen the tolerance. In the barrel sauna, Dormand-Prince takes 2.5× the steps of TR-BDF2.
3. **Why is γ = 2 − √2 special in TR-BDF2?** It makes the trapezoidal stage's coefficient γ/2 equal the BDF2 stage's (1 − γ)/(2 − γ). Both nonlinear solves then share one iteration matrix, and therefore one LU factorisation per step.
4. **Why CMA-ES rather than gradient descent for the ladle plan?** The objective jumps when a ladle moves past a thermostat click, has flat regions where a ladle is too small to matter, and its gradient is not available cheaply. CMA-ES only ranks samples, is invariant to monotone transformations of the objective, and learns the correlations between variables (an earlier ladle can be smaller).
5. **What is the difference between first-order and total Sobol' indices?** First order is the share of variance explained by an input alone. Total adds every interaction it takes part in. If total ≫ first, the input matters through interactions. If both are near zero, you can fix that input at any reasonable value.

## Extension ideas

1. **Wood-fired heaters.** Replace the thermostat with a fire model (burn rate driven by the air intake, refuelling events) and let the planner also choose when to add logs.
2. **Calibration from a thermometer log.** Fit wall U, stone transfer and the gradient to a recorded preheat curve by maximum likelihood. The Sobol' ranking says stone transfer is the one to pin down first.
3. **Two-zone steam plume.** Split the air into an upper and a lower zone with a buoyant plume above the stones, so people on the top and lower benches get different plans from the same ladles.

## References

- Gagge A.P., Stolwijk J.A.J., Nishi Y. (1971). An effective temperature scale based on a simple model of human physiological regulatory response. *ASHRAE Transactions* 77.
- Gagge A.P., Fobelets A.P., Berglund L.G. (1986). A standard predictive index of human response to the thermal environment. *ASHRAE Transactions* 92.
- Henriques F.C. (1947). Studies of thermal injury V. *Archives of Pathology* 43.
- Hyland R.W., Wexler A. (1983). Formulations for the thermodynamic properties of the saturated phases of H2O. *ASHRAE Transactions* 89.
- Bank R.E. et al. (1985). Transient simulation of silicon devices and circuits. *IEEE Trans. CAD* 4. Hosea M.E., Shampine L.F. (1996). Analysis and implementation of TR-BDF2. *Applied Numerical Mathematics* 20.
- Dormand J.R., Prince P.J. (1980). A family of embedded Runge-Kutta formulae. *J. Comput. Appl. Math.* 6.
- Hansen N. (2016). The CMA Evolution Strategy: A Tutorial. arXiv:1604.00772. Auger A., Hansen N. (2005). A restart CMA evolution strategy with increasing population size. *CEC 2005*.
- Saltelli A. et al. (2010). Variance based sensitivity analysis of model output. *Computer Physics Communications* 181. Jansen M.J.W. (1999). Analysis of variance designs for model output. *Computer Physics Communications* 117.
- McKay M.D., Beckman R.J., Conover W.J. (1979). A comparison of three methods for selecting values of input variables. *Technometrics* 21.
- DuBois D., DuBois E.F. (1916). A formula to estimate the approximate surface area if height and weight be known. *Archives of Internal Medicine* 17.
