use topplecue::physics::*;

const STD: Domino = Domino {
    height: 0.048,
    thickness: 0.0075,
};

#[test]
fn contact_angle_matches_the_contact_relation() {
    let s = 0.024;
    let c = STD.contact_angle(s);
    // h sin(theta_i - 0) = s cos 0 - t when the next domino is upright.
    assert!((STD.height * c.sin() - (s - STD.thickness)).abs() < 1e-12);
    let (angles, _) = train_shape(&STD, s, 0.0, 2);
    assert!((angles[1] - c).abs() < 1e-12);
}

#[test]
fn leaning_train_settles_at_the_resting_angle() {
    let s = 0.024;
    let (angles, rates) = train_shape(&STD, s, 0.3, 40);
    let rest = STD.resting_angle(s);
    assert!((angles[39] - rest).abs() < 1e-6, "{} vs {}", angles[39], rest);
    assert!(rates[39].abs() < 1e-6, "far dominoes barely move");
}

/// Independent check of the first fall: integrate the single block's
/// equation of motion with RK4 and compare with the energy quadrature.
#[test]
fn first_fall_time_matches_rk4() {
    let s = 0.03;
    let push = 4.0;
    let run = simulate_line(&STD, s, push, 0.0, 1).unwrap();
    let (h, t) = (STD.height, STD.thickness);
    let i = STD.inertia();
    let acc = |th: f64| G * (0.5 * h * th.sin() - 0.5 * t * th.cos()) / i;
    let (mut th, mut w, mut time) = (0.0f64, push, 0.0);
    let dt = 1e-6;
    let target = STD.contact_angle(s);
    while th < target {
        let (k1t, k1w) = (w, acc(th));
        let (k2t, k2w) = (w + 0.5 * dt * k1w, acc(th + 0.5 * dt * k1t));
        let (k3t, k3w) = (w + 0.5 * dt * k2w, acc(th + 0.5 * dt * k2t));
        let (k4t, k4w) = (w + dt * k3w, acc(th + dt * k3t));
        th += dt / 6.0 * (k1t + 2.0 * k2t + 2.0 * k3t + k4t);
        w += dt / 6.0 * (k1w + 2.0 * k2w + 2.0 * k3w + k4w);
        time += dt;
    }
    assert!((time - run.gaps[0]).abs() < 2e-5, "rk4 {time} vs quadrature {}", run.gaps[0]);
}

#[test]
fn impacts_never_create_energy() {
    for s in [0.018, 0.024, 0.035, 0.044] {
        for k in [0, 1, 5, 30] {
            let (before, after) = impact_energies(&STD, s, 4.0, k).unwrap();
            assert!(after <= before + 1e-12, "s={s} k={k}: {after} > {before}");
            assert!(after > 0.0);
        }
    }
}

#[test]
fn steady_wave_forgets_the_push() {
    let (a, _) = steady_wave(&STD, 0.025, 4.0, 0.0).unwrap();
    let (b, _) = steady_wave(&STD, 0.025, 9.0, 0.0).unwrap();
    assert!((a - b).abs() / a < 1e-4, "{a} vs {b}");
}

/// Dimensional analysis: scaling every length by k scales time by sqrt(k).
#[test]
fn bigger_dominoes_scale_like_sqrt_length() {
    let big = Domino {
        height: STD.height * 4.0,
        thickness: STD.thickness * 4.0,
    };
    let (a, _) = steady_wave(&STD, 0.025, 4.0, 0.0).unwrap();
    let (b, _) = steady_wave(&big, 0.1, 2.0, 0.0).unwrap();
    assert!((b / a - 2.0).abs() < 1e-3, "ratio {}", b / a);
}

#[test]
fn speed_is_realistic_and_falls_with_pitch() {
    let table = WaveTable::build(&STD, 0.016, 0.045, 4.0, 0.0, 30).unwrap();
    let mut last = f64::INFINITY;
    for i in 0..30 {
        let s = 0.016 + 0.029 * i as f64 / 29.0;
        let v = table.speed(s);
        assert!((0.8..1.8).contains(&v), "v={v} at s={s}");
        assert!(v < last);
        last = v;
    }
}

#[test]
fn table_interpolation_is_close_to_direct_simulation() {
    let table = WaveTable::build(&STD, 0.016, 0.045, 4.0, 0.0, 160).unwrap();
    for s in [0.01633, 0.0251, 0.0377, 0.04466] {
        let (tau, startup) = steady_wave(&STD, s, 4.0, 0.0).unwrap();
        assert!((table.tau(s) - tau).abs() / tau < 1e-3);
        assert!((table.startup(s) - startup).abs() < 2e-3);
    }
}

#[test]
fn bad_geometry_and_weak_pushes_are_reported() {
    assert_eq!(simulate_line(&STD, 0.005, 4.0, 0.0, 3).unwrap_err(), PhysicsError::TooClose);
    assert_eq!(simulate_line(&STD, 0.06, 4.0, 0.0, 3).unwrap_err(), PhysicsError::TooFar);
    // Too gentle to tip the first domino over its edge.
    assert_eq!(simulate_line(&STD, 0.025, 1.0, 0.0, 3).unwrap_err(), PhysicsError::Stalled);
}

#[test]
fn loss_slows_the_wave_and_calibration_recovers_it() {
    let s = 0.025;
    let ideal = simulate_line(&STD, s, 4.0, 0.0, 39).unwrap();
    let lossy = simulate_line(&STD, s, 4.0, 0.1, 39).unwrap();
    let t_ideal: f64 = ideal.gaps.iter().sum();
    let t_lossy: f64 = lossy.gaps.iter().sum();
    assert!(t_lossy > t_ideal);
    let (loss, clamped) = calibrate_loss(&STD, s, 4.0, 40, t_lossy).unwrap();
    assert!(!clamped);
    assert!((loss - 0.1).abs() < 1e-4, "loss {loss}");
    // Faster than the ideal model can go: clamped to zero loss.
    let (loss, clamped) = calibrate_loss(&STD, s, 4.0, 40, t_ideal * 0.5).unwrap();
    assert!(clamped && loss == 0.0);
}
