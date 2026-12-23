use super::*;

fn names(names: &[&str]) -> BTreeSet<String> {
    names.iter().map(|name| (*name).to_owned()).collect()
}

/// Nothing covers the panels.
fn open() -> PanelCover {
    PanelCover::default()
}

fn lid_closed() -> PanelCover {
    PanelCover {
        lid_closed: true,
        ..PanelCover::default()
    }
}

/// The phone screen is kept off beside a monitor, and each of `shown` has
/// shown a frame.
fn monitor_covers(shown: &[&str]) -> PanelCover {
    let mut monitors = MonitorChecks::default();
    for name in shown {
        monitors.record(name, MonitorFlip::Timed);
    }
    PanelCover {
        lid_closed: false,
        monitor_covers: true,
        monitors,
    }
}

#[test]
fn unplugging_the_preferred_display_lights_the_disabled_panel() {
    let selection = select_outputs(["DSI-1"], &names(&["DSI-1"]), &open());
    assert_eq!(selection.lit, names(&["DSI-1"]));
    assert_eq!(
        selection.policy,
        OutputPolicy::Fallback {
            output: "DSI-1".to_owned()
        }
    );
}

#[test]
fn a_connected_preferred_display_leaves_disabled_outputs_off() {
    let selection = select_outputs(["DP-1", "DSI-1"], &names(&["DSI-1"]), &open());
    assert_eq!(selection.lit, names(&["DP-1"]));
    assert_eq!(selection.unlit, ["DSI-1"]);
    assert_eq!(selection.policy, OutputPolicy::Preferred);
}

#[test]
fn fallback_prefers_a_visible_panel_over_an_external_display() {
    let selection = select_outputs(
        ["HDMI-A-1", "eDP-1"],
        &names(&["HDMI-A-1", "eDP-1"]),
        &open(),
    );
    assert_eq!(selection.lit, names(&["eDP-1"]));
}

#[test]
fn fallback_uses_an_external_display_when_the_lid_covers_the_panel() {
    let selection = select_outputs(
        ["HDMI-A-1", "eDP-1"],
        &names(&["HDMI-A-1", "eDP-1"]),
        &lid_closed(),
    );
    assert_eq!(selection.lit, names(&["HDMI-A-1"]));
}

#[test]
fn a_covered_panel_is_never_lit_as_a_fallback() {
    let selection = select_outputs(["eDP-1"], &names(&["eDP-1"]), &lid_closed());
    assert!(selection.lit.is_empty());
    assert_eq!(selection.policy, OutputPolicy::Covered);
}

#[test]
fn no_connected_output_is_not_a_policy_override() {
    let selection = select_outputs(std::iter::empty(), &names(&["DSI-1"]), &open());
    assert!(selection.lit.is_empty());
    assert_eq!(selection.policy, OutputPolicy::Preferred);
}

#[test]
fn closing_the_lid_turns_off_the_panel_only_while_another_display_stays_on() {
    let docked = select_outputs(["DP-1", "eDP-1"], &names(&[]), &lid_closed());
    assert_eq!(docked.lit, names(&["DP-1"]));
    assert_eq!(
        docked.policy,
        OutputPolicy::Clamshell {
            covered: vec!["eDP-1".to_owned()],
            reason: CoverReason::Lid,
        }
    );

    let undocked = select_outputs(["eDP-1"], &names(&[]), &lid_closed());
    assert_eq!(undocked.lit, names(&["eDP-1"]));
    assert_eq!(undocked.policy, OutputPolicy::Preferred);

    let external_disabled = select_outputs(["DP-1", "eDP-1"], &names(&["DP-1"]), &lid_closed());
    assert_eq!(external_disabled.lit, names(&["eDP-1"]));
}

#[test]
fn only_the_fallback_and_covered_panels_are_decided_by_policy() {
    let docked = select_outputs(["DP-1", "eDP-1"], &names(&[]), &lid_closed());
    assert!(docked.policy.overrides("eDP-1"));
    assert!(!docked.policy.overrides("DP-1"));

    let fallback = select_outputs(["DSI-1"], &names(&["DSI-1"]), &open());
    assert!(fallback.policy.overrides("DSI-1"));

    let preferred = select_outputs(["DP-1", "DSI-1"], &names(&["DSI-1"]), &open());
    assert!(!preferred.policy.overrides("DSI-1"));
}

#[test]
fn settings_changes_during_a_fallback_keep_the_saved_preference() {
    let saved = names(&["DSI-1"]);
    let reconciled = reconcile_disabled_outputs(&["DSI-1"], &saved, &open(), |_| true);
    assert_eq!(reconciled, saved);
}

#[test]
fn settings_changes_in_clamshell_mode_keep_the_panel_enabled() {
    let reconciled =
        reconcile_disabled_outputs(&["DP-1", "eDP-1"], &names(&[]), &lid_closed(), |name| {
            name == "DP-1"
        });
    assert!(reconciled.is_empty());
}

#[test]
fn enabling_another_display_during_a_fallback_keeps_the_fallback_lit() {
    let reconciled = reconcile_disabled_outputs(
        &["DSI-1", "HDMI-A-1"],
        &names(&["DSI-1", "HDMI-A-1"]),
        &open(),
        |_| true,
    );
    assert!(reconciled.is_empty());
}

#[test]
fn explicit_toggles_become_saved_preferences() {
    let reconciled = reconcile_disabled_outputs(&["DP-1", "DSI-1"], &names(&[]), &open(), |name| {
        name == "DP-1"
    });
    assert_eq!(reconciled, names(&["DSI-1"]));

    let reconciled =
        reconcile_disabled_outputs(&["DP-1", "DSI-1"], &names(&["DSI-1"]), &open(), |_| true);
    assert!(reconciled.is_empty());
}

#[test]
fn a_monitor_covers_the_phone_screen_once_it_has_shown_a_frame() {
    let waiting = monitor_covers(&[]);
    let selection = select_outputs(["DP-1", "DSI-1"], &names(&[]), &waiting);
    assert_eq!(selection.lit, names(&["DP-1", "DSI-1"]));
    assert_eq!(selection.policy, OutputPolicy::Preferred);

    let shown = monitor_covers(&["DP-1"]);
    let selection = select_outputs(["DP-1", "DSI-1"], &names(&[]), &shown);
    assert_eq!(selection.lit, names(&["DP-1"]));
    assert_eq!(selection.dark_panels(), ["DSI-1"]);
    assert_eq!(
        selection.policy,
        OutputPolicy::Clamshell {
            covered: vec!["DSI-1".to_owned()],
            reason: CoverReason::Monitor,
        }
    );
}

#[test]
fn a_monitor_covers_nothing_while_the_phone_screen_stays_on_beside_it() {
    let mut cover = monitor_covers(&["DP-1"]);
    cover.monitor_covers = false;
    let selection = select_outputs(["DP-1", "DSI-1"], &names(&[]), &cover);
    assert_eq!(selection.lit, names(&["DP-1", "DSI-1"]));
}

#[test]
fn a_monitor_that_disabled_turns_off_covers_nothing() {
    let cover = monitor_covers(&["DP-1"]);
    let selection = select_outputs(["DP-1", "DSI-1"], &names(&["DP-1"]), &cover);
    assert_eq!(selection.lit, names(&["DSI-1"]));
    assert_eq!(selection.policy, OutputPolicy::Preferred);

    // Every output disabled: the visible panel is the fallback, not the
    // monitor that was told to stay off.
    let selection = select_outputs(["DP-1", "DSI-1"], &names(&["DP-1", "DSI-1"]), &cover);
    assert_eq!(selection.lit, names(&["DSI-1"]));
}

#[test]
fn unplugging_the_monitor_lights_the_phone_screen() {
    let cover = monitor_covers(&["DP-1"]);
    let selection = select_outputs(["DSI-1"], &names(&[]), &cover);
    assert_eq!(selection.lit, names(&["DSI-1"]));
    assert_eq!(selection.policy, OutputPolicy::Preferred);
}

#[test]
fn settings_changes_beside_a_covering_monitor_keep_the_panel_enabled() {
    let cover = monitor_covers(&["DP-1"]);
    let reconciled = reconcile_disabled_outputs(&["DP-1", "DSI-1"], &names(&[]), &cover, |name| {
        name == "DP-1"
    });
    assert!(reconciled.is_empty());
}

#[test]
fn a_monitor_that_never_shows_a_frame_fails_and_covers_nothing() {
    let mut checks = MonitorChecks::default();
    for _ in 1..UNTIMED_FLIPS_BEFORE_FAILURE {
        assert_eq!(checks.record("DP-1", MonitorFlip::Untimed), None);
    }
    assert_eq!(
        checks.record("DP-1", MonitorFlip::Untimed),
        Some(MonitorChange::Failed)
    );
    // A late frame does not bring it back: only a reconnection does.
    assert_eq!(checks.record("DP-1", MonitorFlip::Timed), None);
    assert!(!checks.shown("DP-1"));

    checks.retain_connected(|_| false);
    assert_eq!(
        checks.record("DP-1", MonitorFlip::Timed),
        Some(MonitorChange::Shown)
    );
}

#[test]
fn a_monitor_whose_frames_stop_fails() {
    let mut checks = MonitorChecks::default();
    assert_eq!(
        checks.record("DP-1", MonitorFlip::Timed),
        Some(MonitorChange::Shown)
    );
    for _ in 1..UNTIMED_FLIPS_BEFORE_FAILURE {
        assert_eq!(checks.record("DP-1", MonitorFlip::Untimed), None);
    }
    assert!(checks.shown("DP-1"));
    assert_eq!(
        checks.record("DP-1", MonitorFlip::Untimed),
        Some(MonitorChange::Failed)
    );
    assert!(!checks.shown("DP-1"));
}

#[test]
fn a_timed_flip_ends_a_run_of_untimed_ones() {
    let mut checks = MonitorChecks::default();
    checks.record("DP-1", MonitorFlip::Timed);
    for _ in 0..3 {
        for _ in 1..UNTIMED_FLIPS_BEFORE_FAILURE {
            checks.record("DP-1", MonitorFlip::Untimed);
        }
        assert_eq!(checks.record("DP-1", MonitorFlip::Timed), None);
    }
    assert!(checks.shown("DP-1"));
}

#[test]
fn a_stall_fails_a_monitor_at_once() {
    let mut checks = MonitorChecks::default();
    checks.record("DP-1", MonitorFlip::Timed);
    assert_eq!(
        checks.record("DP-1", MonitorFlip::Stalled),
        Some(MonitorChange::Failed)
    );
    let cover = PanelCover {
        lid_closed: false,
        monitor_covers: true,
        monitors: checks,
    };
    let selection = select_outputs(["DP-1", "DSI-1"], &names(&[]), &cover);
    assert_eq!(selection.lit, names(&["DP-1", "DSI-1"]));
}

#[test]
fn built_in_panels_are_never_followed_as_monitors() {
    let mut checks = MonitorChecks::default();
    assert_eq!(checks.record("DSI-1", MonitorFlip::Timed), None);
    assert!(!checks.shown("DSI-1"));
}

#[test]
fn only_a_dark_panel_waits_for_the_debounce_and_only_while_a_monitor_may_cover_it() {
    let cover = monitor_covers(&[]);
    assert!(cover.panel_waits_for_debounce("DSI-1", false));
    assert!(!cover.panel_waits_for_debounce("DSI-1", true));
    assert!(!cover.panel_waits_for_debounce("DP-1", false));
    assert!(!open().panel_waits_for_debounce("DSI-1", false));
}

#[test]
fn flip_clamshell_switches_between_inner_and_cover_dsi_panels() {
    let open_sel = select_outputs(["DSI-1", "DSI-2"], &names(&[]), &open());
    assert_eq!(open_sel.lit, names(&["DSI-1"]));
    assert_eq!(open_sel.unlit, ["DSI-2"]);
    assert_eq!(
        open_sel.policy,
        OutputPolicy::Clamshell {
            covered: vec!["DSI-2".to_owned()],
            reason: CoverReason::Lid,
        }
    );

    let closed_sel = select_outputs(["DSI-1", "DSI-2"], &names(&[]), &lid_closed());
    assert_eq!(closed_sel.lit, names(&["DSI-2"]));
    assert_eq!(closed_sel.unlit, ["DSI-1"]);
    assert_eq!(
        closed_sel.policy,
        OutputPolicy::Clamshell {
            covered: vec!["DSI-1".to_owned()],
            reason: CoverReason::Lid,
        }
    );
}

#[test]
fn flip_clamshell_fallback_and_reconcile_keep_saved_preferences() {
    let closed_fallback =
        select_outputs(["DSI-1", "DSI-2"], &names(&["DSI-1", "DSI-2"]), &lid_closed());
    assert_eq!(closed_fallback.lit, names(&["DSI-2"]));
    assert_eq!(
        closed_fallback.policy,
        OutputPolicy::Fallback {
            output: "DSI-2".to_owned()
        }
    );

    let reconciled_open =
        reconcile_disabled_outputs(&["DSI-1", "DSI-2"], &names(&[]), &open(), |n| n == "DSI-1");
    assert!(reconciled_open.is_empty());

    let reconciled_closed =
        reconcile_disabled_outputs(&["DSI-1", "DSI-2"], &names(&[]), &lid_closed(), |n| {
            n == "DSI-2"
        });
    assert!(reconciled_closed.is_empty());
}

#[test]
fn flip_clamshell_never_lights_the_panel_the_lid_covers() {
    let open_sel = select_outputs(["DSI-1", "DSI-2"], &names(&["DSI-1"]), &open());
    assert_eq!(open_sel.lit, names(&["DSI-1"]));
    assert_eq!(open_sel.unlit, ["DSI-2"]);
    assert_eq!(
        open_sel.policy,
        OutputPolicy::Fallback {
            output: "DSI-1".to_owned()
        }
    );

    let closed_sel = select_outputs(["DSI-1", "DSI-2"], &names(&["DSI-2"]), &lid_closed());
    assert_eq!(closed_sel.lit, names(&["DSI-2"]));
    assert_eq!(closed_sel.unlit, ["DSI-1"]);
    assert_eq!(
        closed_sel.policy,
        OutputPolicy::Fallback {
            output: "DSI-2".to_owned()
        }
    );

    let reversed = select_outputs(["DSI-2", "DSI-1"], &names(&["DSI-2"]), &lid_closed());
    assert_eq!(reversed.lit, names(&["DSI-2"]));
    assert_eq!(
        reversed.policy,
        OutputPolicy::Fallback {
            output: "DSI-2".to_owned()
        }
    );

    let open_docked = select_outputs(
        ["DSI-1", "DSI-2", "DP-1"],
        &names(&["DSI-1", "DP-1"]),
        &open(),
    );
    assert_eq!(open_docked.lit, names(&["DSI-1"]));
    assert_eq!(open_docked.unlit, ["DSI-2", "DP-1"]);

    let closed_docked = select_outputs(
        ["DSI-1", "DSI-2", "DP-1"],
        &names(&["DSI-2", "DP-1"]),
        &lid_closed(),
    );
    assert_eq!(closed_docked.lit, names(&["DSI-2"]));
    assert_eq!(closed_docked.unlit, ["DSI-1", "DP-1"]);
}

#[test]
fn flip_clamshell_docked_keeps_the_visible_panel_and_desk_lit() {
    let open_sel = select_outputs(["DSI-1", "DSI-2", "DP-1"], &names(&[]), &open());
    assert_eq!(open_sel.lit, names(&["DP-1", "DSI-1"]));
    assert_eq!(open_sel.unlit, ["DSI-2"]);
    assert_eq!(
        open_sel.policy,
        OutputPolicy::Clamshell {
            covered: vec!["DSI-2".to_owned()],
            reason: CoverReason::Lid,
        }
    );

    let closed_sel = select_outputs(["DSI-1", "DSI-2", "DP-1"], &names(&[]), &lid_closed());
    assert_eq!(closed_sel.lit, names(&["DP-1", "DSI-2"]));
    assert_eq!(closed_sel.unlit, ["DSI-1"]);
    assert_eq!(
        closed_sel.policy,
        OutputPolicy::Clamshell {
            covered: vec!["DSI-1".to_owned()],
            reason: CoverReason::Lid,
        }
    );
}

#[test]
fn flip_clamshell_lights_only_the_visible_panel_for_every_preference() {
    let outputs = ["DSI-1", "DSI-2", "DP-1"];
    for mask in 0..(1u8 << outputs.len()) {
        let disabled = outputs
            .iter()
            .enumerate()
            .filter(|(bit, _)| mask & (1u8 << *bit) != 0)
            .map(|(_, name)| (*name).to_owned())
            .collect::<BTreeSet<_>>();
        for is_closed in [false, true] {
            let cover = if is_closed { lid_closed() } else { open() };
            let selection = select_outputs(outputs, &disabled, &cover);
            let covered = if is_closed { "DSI-1" } else { "DSI-2" };
            let visible = if is_closed { "DSI-2" } else { "DSI-1" };
            let lit_dsi = selection
                .lit
                .iter()
                .filter(|name| name.starts_with("DSI-"))
                .count();
            assert!(lit_dsi <= 1, "mask {mask} lid {is_closed}: {selection:?}");
            assert!(
                !selection.lit.contains(covered),
                "mask {mask} lid {is_closed}: covered {covered} lit: {selection:?}"
            );
            if !selection.lit.contains("DP-1") {
                assert!(
                    selection.lit.contains(visible),
                    "mask {mask} lid {is_closed}: no visible display lit: {selection:?}"
                );
            }
        }
    }
}

#[test]
fn flip_clamshell_reconcile_preserves_preferences_without_darkening_the_visible_panel() {
    let reconciled = reconcile_disabled_outputs(
        &["DSI-1", "DSI-2"],
        &names(&["DSI-2"]),
        &lid_closed(),
        |name| name == "DSI-1",
    );
    assert_eq!(reconciled, names(&["DSI-2"]));
    let selection = select_outputs(["DSI-1", "DSI-2"], &reconciled, &lid_closed());
    assert_eq!(selection.lit, names(&["DSI-2"]));

    let reconciled = reconcile_disabled_outputs(
        &["DSI-1", "DSI-2"],
        &names(&["DSI-1"]),
        &open(),
        |name| name == "DSI-2",
    );
    assert_eq!(reconciled, names(&["DSI-1"]));
    let selection = select_outputs(["DSI-1", "DSI-2"], &reconciled, &open());
    assert_eq!(selection.lit, names(&["DSI-1"]));
}
