//! Rigid-body model of a toppling domino line.
//!
//! Every domino is a rectangular block of height `h` and thickness `t` that
//! tips over its front bottom edge. Domino `i` stands with its front edge at
//! `x = i * s`, where `s` is the pitch (front-to-front spacing).
//!
//! While domino `i` leans on domino `i + 1`, its front top corner slides on
//! the back face of `i + 1`. That contact fixes the angle of `i` from the
//! angle of `i + 1`:
//!
//! ```text
//! h * sin(theta_i - theta_{i+1}) = s * cos(theta_{i+1}) - t
//! ```
//!
//! so the whole leaning train moves with one degree of freedom: the angle of
//! the front domino. Between impacts the contacts are frictionless, so energy
//! is conserved and the speed follows from kinetic plus potential energy.
//! When the front domino strikes a new one, the impact is perfectly plastic:
//! the velocities after it are the mass-weighted projection of the velocities
//! before it onto the motions the new contact allows (Carnot's theorem).

/// Gravity, m/s^2.
pub const G: f64 = 9.81;

/// How many leaning dominoes behind the front are tracked. Further back they
/// are at rest on each other at the resting angle and no longer move.
pub const TRAIN_CAP: usize = 24;

/// Simpson intervals used to integrate the time of each fall.
const SIMPSON_N: usize = 96;

/// The size of one domino, in metres.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Domino {
    pub height: f64,
    pub thickness: f64,
}

/// Why a line of dominoes cannot be simulated.
#[derive(Debug, Clone, PartialEq)]
pub enum PhysicsError {
    /// The gap is too wide: the falling domino never reaches the next one.
    TooFar,
    /// The pitch is no wider than a domino: they would overlap.
    TooClose,
    /// The wave ran out of energy and stopped.
    Stalled,
}

impl std::fmt::Display for PhysicsError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PhysicsError::TooFar => write!(f, "gap is wider than a domino is tall"),
            PhysicsError::TooClose => write!(f, "pitch is not wider than a domino is thick"),
            PhysicsError::Stalled => write!(f, "the wave stalled"),
        }
    }
}

impl Domino {
    /// Moment of inertia about the tipping edge, divided by mass.
    pub fn inertia(&self) -> f64 {
        (self.height * self.height + self.thickness * self.thickness) / 3.0
    }

    /// Height of the centre of mass at tilt angle `theta`.
    pub fn centre_height(&self, theta: f64) -> f64 {
        0.5 * self.thickness * theta.sin() + 0.5 * self.height * theta.cos()
    }

    /// Angle the front domino reaches when it first touches the next one.
    pub fn contact_angle(&self, s: f64) -> f64 {
        ((s - self.thickness) / self.height).asin()
    }

    /// Angle at which fallen dominoes come to rest on each other.
    pub fn resting_angle(&self, s: f64) -> f64 {
        (self.thickness / s).acos()
    }

    fn check(&self, s: f64) -> Result<(), PhysicsError> {
        if s.is_nan() || s <= self.thickness {
            return Err(PhysicsError::TooClose);
        }
        if s - self.thickness >= self.height {
            return Err(PhysicsError::TooFar);
        }
        Ok(())
    }
}

/// Angle of the domino behind one at angle `next`, and the derivative of
/// that angle with respect to `next`.
fn behind(d: &Domino, s: f64, next: f64) -> (f64, f64) {
    let arg = ((s * next.cos() - d.thickness) / d.height).clamp(-1.0, 1.0);
    let theta = next + arg.asin();
    let root = (1.0 - arg * arg).max(1e-12).sqrt();
    let deriv = 1.0 - (s * next.sin() / d.height) / root;
    (theta, deriv)
}

/// Shape of the train when its front domino is at angle `front`:
/// the angles (front first) and each angle's rate per unit front rate.
pub fn train_shape(d: &Domino, s: f64, front: f64, members: usize) -> (Vec<f64>, Vec<f64>) {
    let mut angles = Vec::with_capacity(members);
    let mut rates = Vec::with_capacity(members);
    let (mut a, mut r) = (front, 1.0);
    for _ in 0..members {
        angles.push(a);
        rates.push(r);
        let (na, nd) = behind(d, s, a);
        r *= nd;
        a = na;
    }
    (angles, rates)
}

/// Potential energy per unit mass, and effective inertia sum(rate^2),
/// for a train whose front is at angle `front`.
fn energy_terms(d: &Domino, s: f64, front: f64, members: usize) -> (f64, f64) {
    let (angles, rates) = train_shape(d, s, front, members);
    let pot: f64 = angles.iter().map(|&a| G * d.centre_height(a)).sum();
    let inert: f64 = rates.iter().map(|r| r * r).sum();
    (pot, inert)
}

/// Result of simulating a straight line.
#[derive(Debug, Clone)]
pub struct LineRun {
    /// `gaps[k]` is the time from domino `k` starting to fall (or being
    /// struck) until it strikes domino `k + 1`, in seconds.
    pub gaps: Vec<f64>,
    /// Front angular speed just after each impact, rad/s (index k: after
    /// domino k + 1 is struck).
    pub omegas: Vec<f64>,
}

/// Simulate `steps` impacts along a straight line at pitch `s`, starting
/// with domino 0 pushed at angular speed `push` (rad/s). `loss` is the
/// extra fraction of angular speed lost at each impact (friction, sound),
/// from 0 (ideal) to below 1.
pub fn simulate_line(d: &Domino, s: f64, push: f64, loss: f64, steps: usize) -> Result<LineRun, PhysicsError> {
    d.check(s)?;
    let contact = d.contact_angle(s);
    let inertia = d.inertia();
    let mut omega = push;
    let mut gaps = Vec::with_capacity(steps);
    let mut omegas = Vec::with_capacity(steps);
    for k in 0..steps {
        let members = (k + 1).min(TRAIN_CAP);
        let (pot0, inert0) = energy_terms(d, s, 0.0, members);
        let energy = 0.5 * inertia * inert0 * omega * omega + pot0;
        let speed = |phi: f64| -> Result<f64, PhysicsError> {
            let (pot, inert) = energy_terms(d, s, phi, members);
            let kinetic = energy - pot;
            if kinetic <= 1e-15 {
                return Err(PhysicsError::Stalled);
            }
            Ok((2.0 * kinetic / (inertia * inert)).sqrt())
        };
        // Simpson's rule on dt = dphi / phidot.
        let hstep = contact / SIMPSON_N as f64;
        let mut sum = 0.0;
        for j in 0..=SIMPSON_N {
            let w = if j == 0 || j == SIMPSON_N {
                1.0
            } else if j % 2 == 1 {
                4.0
            } else {
                2.0
            };
            sum += w / speed(j as f64 * hstep)?;
        }
        gaps.push(sum * hstep / 3.0);
        let before = speed(contact)?;
        // Plastic impact: project old velocities onto the new train's shape.
        let (_, old_rates) = train_shape(d, s, contact, members);
        let new_members = (k + 2).min(TRAIN_CAP);
        let (_, new_rates) = train_shape(d, s, 0.0, new_members);
        let mut dot = 0.0;
        for (j, nr) in new_rates.iter().enumerate().skip(1) {
            if let Some(or) = old_rates.get(j - 1) {
                dot += nr * or * before;
            }
        }
        let norm: f64 = new_rates.iter().map(|r| r * r).sum();
        omega = (dot / norm) * (1.0 - loss);
        if omega.is_nan() || omega <= 1e-9 {
            return Err(PhysicsError::Stalled);
        }
        omegas.push(omega);
    }
    Ok(LineRun { gaps, omegas })
}

/// Kinetic energy (per unit mass) just before and just after impact `k`
/// of a line; used to check that impacts never create energy.
pub fn impact_energies(d: &Domino, s: f64, push: f64, k: usize) -> Result<(f64, f64), PhysicsError> {
    let run = simulate_line(d, s, push, 0.0, k + 1)?;
    let contact = d.contact_angle(s);
    let members = (k + 1).min(TRAIN_CAP);
    let omega_in = if k == 0 { push } else { run.omegas[k - 1] };
    let (pot0, inert0) = energy_terms(d, s, 0.0, members);
    let energy = 0.5 * d.inertia() * inert0 * omega_in * omega_in + pot0;
    let (pot_c, _) = energy_terms(d, s, contact, members);
    let before = energy - pot_c;
    let new_members = (k + 2).min(TRAIN_CAP);
    let (_, inert_new) = energy_terms(d, s, 0.0, new_members);
    let after = 0.5 * d.inertia() * inert_new * run.omegas[k] * run.omegas[k];
    Ok((before, after))
}

/// Steps simulated to reach the steady wave.
pub const SETTLE_STEPS: usize = 48;

/// Steady wave: seconds per domino at pitch `s`, and the extra start-up
/// time a pushed line takes over its first `SETTLE_STEPS` dominoes.
pub fn steady_wave(d: &Domino, s: f64, push: f64, loss: f64) -> Result<(f64, f64), PhysicsError> {
    let run = simulate_line(d, s, push, loss, SETTLE_STEPS)?;
    let tail = &run.gaps[SETTLE_STEPS - 6..];
    let tau = tail.iter().sum::<f64>() / tail.len() as f64;
    let total: f64 = run.gaps.iter().sum();
    Ok((tau, total - tau * SETTLE_STEPS as f64))
}

/// Seconds-per-domino table over a range of pitches, for fast lookups.
#[derive(Debug, Clone)]
pub struct WaveTable {
    pub s_min: f64,
    pub s_max: f64,
    pub tau: Vec<f64>,
    pub startup: Vec<f64>,
}

impl WaveTable {
    pub fn build(d: &Domino, s_min: f64, s_max: f64, push: f64, loss: f64, points: usize) -> Result<Self, PhysicsError> {
        let points = points.max(2);
        let mut tau = Vec::with_capacity(points);
        let mut startup = Vec::with_capacity(points);
        for i in 0..points {
            let s = s_min + (s_max - s_min) * i as f64 / (points - 1) as f64;
            let (t, st) = steady_wave(d, s, push, loss)?;
            tau.push(t);
            startup.push(st);
        }
        Ok(WaveTable {
            s_min,
            s_max,
            tau,
            startup,
        })
    }

    fn lerp(&self, v: &[f64], s: f64) -> f64 {
        if v.len() == 1 || self.s_max <= self.s_min {
            return v[0];
        }
        let x = ((s - self.s_min) / (self.s_max - self.s_min)).clamp(0.0, 1.0) * (v.len() - 1) as f64;
        let i = (x.floor() as usize).min(v.len() - 2);
        let f = x - i as f64;
        v[i] * (1.0 - f) + v[i + 1] * f
    }

    /// Seconds per domino in the steady wave at pitch `s`.
    pub fn tau(&self, s: f64) -> f64 {
        self.lerp(&self.tau, s)
    }

    /// Extra start-up seconds of a pushed line at pitch `s`.
    pub fn startup(&self, s: f64) -> f64 {
        self.lerp(&self.startup, s)
    }

    /// Wave speed in m/s at pitch `s`.
    pub fn speed(&self, s: f64) -> f64 {
        s / self.tau(s)
    }
}

/// Find the impact loss that makes a pushed line of `count` dominoes at
/// pitch `s` take `seconds` from push to the last domino being struck.
/// Returns the loss and whether it had to be clamped.
pub fn calibrate_loss(d: &Domino, s: f64, push: f64, count: usize, seconds: f64) -> Result<(f64, bool), PhysicsError> {
    let time = |loss: f64| -> Result<f64, PhysicsError> {
        let steps = count.saturating_sub(1).max(1);
        let run = simulate_line(d, s, push, loss, steps.min(SETTLE_STEPS))?;
        let mut total: f64 = run.gaps.iter().sum();
        if steps > SETTLE_STEPS {
            let tail = &run.gaps[SETTLE_STEPS - 6..];
            total += (steps - SETTLE_STEPS) as f64 * tail.iter().sum::<f64>() / tail.len() as f64;
        }
        Ok(total)
    };
    let (mut lo, mut hi) = (0.0, 0.6);
    if time(lo)? >= seconds {
        return Ok((0.0, true));
    }
    match time(hi) {
        Ok(t) if t <= seconds => return Ok((hi, true)),
        _ => {}
    }
    for _ in 0..50 {
        let mid = 0.5 * (lo + hi);
        match time(mid) {
            Ok(t) if t < seconds => lo = mid,
            _ => hi = mid,
        }
    }
    Ok((0.5 * (lo + hi), false))
}
