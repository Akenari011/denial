//! Runtime display policy layered over the saved output preferences.
//!
//! `outputs.conf` records which outputs the user wants lit. This policy
//! decides which connected outputs are lit right now. A closed lid covers the
//! built-in panels, and unplugging every preferred output must not leave the
//! desktop dark while another connected output could show it. These decisions
//! are never saved: once a preferred output returns or the lid opens, the
//! saved preferences apply again unchanged.

use std::collections::BTreeSet;

use tracing::{info, warn};

/// Built-in panels share the lid with the keyboard deck.
pub(super) fn is_internal_panel(name: &str) -> bool {
    name.starts_with("DSI-") || name.starts_with("eDP-") || name.starts_with("LVDS-")
}

/// On clamshell flip devices with two built-in DSI panels (inner primary +
/// outer cover), returns the primary inner DSI connector name so the lid
/// toggles between inner (open) and cover (closed) panels.
fn flip_primary_dsi<'a>(connected: &[&'a str]) -> Option<&'a str> {
    let mut dsi = connected.iter().copied().filter(|name| name.starts_with("DSI-"));
    let first = dsi.next()?;
    let second = dsi.next()?;
    // The inner panel is DSI-1; do not depend on the caller's connector order.
    Some(
        [first, second]
            .into_iter()
            .min_by_key(|name| {
                name.strip_prefix("DSI-")
                    .and_then(|id| id.parse::<u32>().ok())
                    .unwrap_or(u32::MAX)
            })
            .unwrap_or(first),
    )
}

fn is_panel_covered(name: &str, flip_primary: Option<&str>, lid_closed: bool) -> bool {
    if let Some(primary) = flip_primary
        && name.starts_with("DSI-")
    {
        return if lid_closed {
            name == primary
        } else {
            name != primary
        };
    }
    lid_closed && is_internal_panel(name)
}

/// The output to light when the saved preferences leave no visible display on.
/// A panel the user can see comes first, because a disabled external output may
/// be a switched-off TV, a projector, or a capture device; any external output
/// comes next. A covered panel is never chosen.
fn fallback_output<'a>(
    connected: &[&'a str],
    flip_primary: Option<&str>,
    lid_closed: bool,
) -> Option<&'a str> {
    let visible_panel = connected
        .iter()
        .copied()
        .find(|name| is_internal_panel(name) && !is_panel_covered(name, flip_primary, lid_closed));
    let external = connected.iter().copied().find(|name| !is_internal_panel(name));
    visible_panel.or(external)
}

/// How the lit outputs relate to the saved preferences.
#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) enum OutputPolicy {
    /// The saved preferences decide every lit output.
    Preferred,
    /// The closed lid covers these built-in panels while another preferred
    /// output stays lit.
    Clamshell { covered: Vec<String> },
    /// The saved preferences light no visible display, so this one stays lit
    /// until a preferred output returns or the lid opens.
    Fallback { output: String },
    /// The saved preferences light no visible display, and no connected
    /// output is visible.
    Covered,
}

impl OutputPolicy {
    /// Whether this policy, rather than the connector and the saved
    /// preferences, decides if `output` is lit.
    pub(super) fn overrides(&self, output: &str) -> bool {
        match self {
            Self::Clamshell { covered } => covered.iter().any(|name| name == output),
            Self::Fallback { output: fallback } => fallback == output,
            Self::Preferred | Self::Covered => false,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) struct OutputSelection {
    pub(super) lit: BTreeSet<String>,
    /// Connected outputs left off, in connector order.
    pub(super) unlit: Vec<String>,
    pub(super) policy: OutputPolicy,
}

/// Chooses which `connected` outputs are lit.
///
/// Preferred outputs are lit, except built-in panels under a closed lid while
/// another preferred output stays lit. When the preferences light no visible
/// display, one visible output is lit anyway. A built-in panel the user can
/// see comes first, because a disabled external output may be a switched-off
/// TV, a projector, or a capture device. Any external output comes next. A
/// covered panel is never chosen: on a clamshell flip device the closed lid
/// hides the inner panel and the open lid hides the cover panel. Nothing is
/// lit until a visible panel or another output appears.
pub(super) fn select_outputs<'a>(
    connected: impl IntoIterator<Item = &'a str>,
    disabled: &BTreeSet<String>,
    lid_closed: bool,
) -> OutputSelection {
    let connected = connected.into_iter().collect::<Vec<_>>();
    let flip_primary = flip_primary_dsi(&connected);
    let preferred = connected
        .iter()
        .copied()
        .filter(|name| !disabled.contains(*name))
        .collect::<Vec<_>>();

    let (lit, policy) = if preferred.is_empty() {
        match fallback_output(&connected, flip_primary, lid_closed) {
            Some(output) => (
                vec![output],
                OutputPolicy::Fallback {
                    output: output.to_owned(),
                },
            ),
            None if connected.is_empty() => (Vec::new(), OutputPolicy::Preferred),
            None => (Vec::new(), OutputPolicy::Covered),
        }
    } else {
        let covered = preferred
            .iter()
            .copied()
            .filter(|name| is_panel_covered(name, flip_primary, lid_closed))
            .collect::<Vec<_>>();
        if covered.is_empty() || (covered.len() == preferred.len() && flip_primary.is_none()) {
            (preferred, OutputPolicy::Preferred)
        } else if covered.len() == preferred.len() {
            // On a clamshell flip device, the covered DSI panel is either the
            // inner panel behind the closed lid or the cover panel facing away
            // while the lid is open. Never light it: prefer the visible panel
            // (or an external display), and leave everything off when none is.
            match fallback_output(&connected, flip_primary, lid_closed) {
                Some(output) => (
                    vec![output],
                    OutputPolicy::Fallback {
                        output: output.to_owned(),
                    },
                ),
                None => (Vec::new(), OutputPolicy::Covered),
            }
        } else {
            let lit = preferred
                .into_iter()
                .filter(|name| !covered.contains(name))
                .collect();
            let covered = covered.into_iter().map(str::to_owned).collect();
            (lit, OutputPolicy::Clamshell { covered })
        }
    };

    let lit = lit.into_iter().map(str::to_owned).collect::<BTreeSet<_>>();
    let unlit = connected
        .into_iter()
        .filter(|name| !lit.contains(*name))
        .map(str::to_owned)
        .collect();
    OutputSelection { lit, unlit, policy }
}

/// Updates the saved preferences so that they light the `requested` outputs.
///
/// Settings submits the outputs it shows as lit. That list includes a
/// fallback output and leaves out panels under the closed lid, so copying it
/// would save those transient states as preferences. A preference changes
/// only where the current preferences would not light the submitted layout.
/// The comparison repeats because one change can end a fallback or a
/// clamshell. A panel under the closed lid stays unlit whatever its
/// preference.
pub(super) fn reconcile_disabled_outputs(
    connected: &[&str],
    disabled: &BTreeSet<String>,
    lid_closed: bool,
    requested: impl Fn(&str) -> bool,
) -> BTreeSet<String> {
    let mut disabled = disabled.clone();
    // Each pass only moves preferences to their requested value, so every
    // preference changes at most once and the loop ends.
    loop {
        let lit = select_outputs(connected.iter().copied(), &disabled, lid_closed).lit;
        let mut changed = false;
        for &name in connected {
            let wanted = requested(name);
            if wanted == lit.contains(name) {
                continue;
            }
            changed |= if wanted {
                disabled.remove(name)
            } else {
                disabled.insert(name.to_owned())
            };
        }
        if !changed {
            return disabled;
        }
    }
}

/// Reports each change of the display policy once, instead of on every
/// connector rescan.
#[derive(Debug, Default)]
pub(super) struct OutputPolicyJournal {
    reported: Option<OutputSelection>,
}

impl OutputPolicyJournal {
    pub(super) fn record(&mut self, selection: &OutputSelection) {
        let previous = self.reported.replace(selection.clone());
        let previous = previous.as_ref();
        if previous.is_some_and(|previous| {
            previous.policy == selection.policy && previous.unlit == selection.unlit
        }) {
            return;
        }
        match &selection.policy {
            OutputPolicy::Preferred => {
                if previous.is_some_and(|previous| previous.policy != OutputPolicy::Preferred) {
                    info!("the saved display preferences apply again");
                }
                if !selection.unlit.is_empty() {
                    info!(
                        off = ?selection.unlit,
                        "leaving connected displays off as the saved preferences ask"
                    );
                }
            }
            OutputPolicy::Clamshell { covered } => info!(
                ?covered,
                "leaving covered built-in panel off while the active display stays on"
            ),
            OutputPolicy::Fallback { output } => warn!(
                output,
                "the saved preferences light no visible display; \
                 keeping this one on until a preferred display returns"
            ),
            OutputPolicy::Covered => warn!(
                off = ?selection.unlit,
                "the saved preferences turn off every connected display and the lid \
                 covers the built-in panel; waiting for the lid to open or another display"
            ),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(names: &[&str]) -> BTreeSet<String> {
        names.iter().map(|name| (*name).to_owned()).collect()
    }

    #[test]
    fn unplugging_the_preferred_display_lights_the_disabled_panel() {
        let selection = select_outputs(["DSI-1"], &names(&["DSI-1"]), false);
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
        let selection = select_outputs(["DP-1", "DSI-1"], &names(&["DSI-1"]), false);
        assert_eq!(selection.lit, names(&["DP-1"]));
        assert_eq!(selection.unlit, ["DSI-1"]);
        assert_eq!(selection.policy, OutputPolicy::Preferred);
    }

    #[test]
    fn fallback_prefers_a_visible_panel_over_an_external_display() {
        let selection =
            select_outputs(["HDMI-A-1", "eDP-1"], &names(&["HDMI-A-1", "eDP-1"]), false);
        assert_eq!(selection.lit, names(&["eDP-1"]));
    }

    #[test]
    fn fallback_uses_an_external_display_when_the_lid_covers_the_panel() {
        let selection = select_outputs(["HDMI-A-1", "eDP-1"], &names(&["HDMI-A-1", "eDP-1"]), true);
        assert_eq!(selection.lit, names(&["HDMI-A-1"]));
    }

    #[test]
    fn a_covered_panel_is_never_lit_as_a_fallback() {
        let selection = select_outputs(["eDP-1"], &names(&["eDP-1"]), true);
        assert!(selection.lit.is_empty());
        assert_eq!(selection.policy, OutputPolicy::Covered);
    }

    #[test]
    fn no_connected_output_is_not_a_policy_override() {
        let selection = select_outputs(std::iter::empty(), &names(&["DSI-1"]), false);
        assert!(selection.lit.is_empty());
        assert_eq!(selection.policy, OutputPolicy::Preferred);
    }

    #[test]
    fn closing_the_lid_turns_off_the_panel_only_while_another_display_stays_on() {
        let docked = select_outputs(["DP-1", "eDP-1"], &names(&[]), true);
        assert_eq!(docked.lit, names(&["DP-1"]));
        assert_eq!(
            docked.policy,
            OutputPolicy::Clamshell {
                covered: vec!["eDP-1".to_owned()]
            }
        );

        let undocked = select_outputs(["eDP-1"], &names(&[]), true);
        assert_eq!(undocked.lit, names(&["eDP-1"]));
        assert_eq!(undocked.policy, OutputPolicy::Preferred);

        let external_disabled = select_outputs(["DP-1", "eDP-1"], &names(&["DP-1"]), true);
        assert_eq!(external_disabled.lit, names(&["eDP-1"]));
    }

    #[test]
    fn only_the_fallback_and_covered_panels_are_decided_by_policy() {
        let docked = select_outputs(["DP-1", "eDP-1"], &names(&[]), true);
        assert!(docked.policy.overrides("eDP-1"));
        assert!(!docked.policy.overrides("DP-1"));

        let fallback = select_outputs(["DSI-1"], &names(&["DSI-1"]), false);
        assert!(fallback.policy.overrides("DSI-1"));

        let preferred = select_outputs(["DP-1", "DSI-1"], &names(&["DSI-1"]), false);
        assert!(!preferred.policy.overrides("DSI-1"));
    }

    #[test]
    fn settings_changes_during_a_fallback_keep_the_saved_preference() {
        let saved = names(&["DSI-1"]);
        let reconciled = reconcile_disabled_outputs(&["DSI-1"], &saved, false, |_| true);
        assert_eq!(reconciled, saved);
    }

    #[test]
    fn settings_changes_in_clamshell_mode_keep_the_panel_enabled() {
        let reconciled =
            reconcile_disabled_outputs(&["DP-1", "eDP-1"], &names(&[]), true, |name| {
                name == "DP-1"
            });
        assert!(reconciled.is_empty());
    }

    #[test]
    fn enabling_another_display_during_a_fallback_keeps_the_fallback_lit() {
        let reconciled = reconcile_disabled_outputs(
            &["DSI-1", "HDMI-A-1"],
            &names(&["DSI-1", "HDMI-A-1"]),
            false,
            |_| true,
        );
        assert!(reconciled.is_empty());
    }

    #[test]
    fn explicit_toggles_become_saved_preferences() {
        let reconciled =
            reconcile_disabled_outputs(&["DP-1", "DSI-1"], &names(&[]), false, |name| {
                name == "DP-1"
            });
        assert_eq!(reconciled, names(&["DSI-1"]));

        let reconciled =
            reconcile_disabled_outputs(&["DP-1", "DSI-1"], &names(&["DSI-1"]), false, |_| true);
        assert!(reconciled.is_empty());
    }

    #[test]
    fn flip_clamshell_switches_between_inner_and_cover_dsi_panels() {
        let open = select_outputs(["DSI-1", "DSI-2"], &names(&[]), false);
        assert_eq!(open.lit, names(&["DSI-1"]));
        assert_eq!(open.unlit, ["DSI-2"]);
        assert_eq!(
            open.policy,
            OutputPolicy::Clamshell {
                covered: vec!["DSI-2".to_owned()]
            }
        );

        let closed = select_outputs(["DSI-1", "DSI-2"], &names(&[]), true);
        assert_eq!(closed.lit, names(&["DSI-2"]));
        assert_eq!(closed.unlit, ["DSI-1"]);
        assert_eq!(
            closed.policy,
            OutputPolicy::Clamshell {
                covered: vec!["DSI-1".to_owned()]
            }
        );
    }

    #[test]
    fn flip_clamshell_fallback_and_reconcile_keep_saved_preferences() {
        let closed_fallback = select_outputs(["DSI-1", "DSI-2"], &names(&["DSI-1", "DSI-2"]), true);
        assert_eq!(closed_fallback.lit, names(&["DSI-2"]));
        assert_eq!(
            closed_fallback.policy,
            OutputPolicy::Fallback {
                output: "DSI-2".to_owned()
            }
        );

        let reconciled_open =
            reconcile_disabled_outputs(&["DSI-1", "DSI-2"], &names(&[]), false, |n| n == "DSI-1");
        assert!(reconciled_open.is_empty());

        let reconciled_closed =
            reconcile_disabled_outputs(&["DSI-1", "DSI-2"], &names(&[]), true, |n| n == "DSI-2");
        assert!(reconciled_closed.is_empty());
    }

    #[test]
    fn flip_clamshell_never_lights_the_panel_the_lid_covers() {
        // While open, a saved preference that leaves only the cover panel on
        // must not light the cover panel facing away from the user.
        let open = select_outputs(["DSI-1", "DSI-2"], &names(&["DSI-1"]), false);
        assert_eq!(open.lit, names(&["DSI-1"]));
        assert_eq!(open.unlit, ["DSI-2"]);
        assert_eq!(
            open.policy,
            OutputPolicy::Fallback {
                output: "DSI-1".to_owned()
            }
        );

        // While closed, a saved preference that leaves only the inner panel on
        // must not light the panel hidden behind the lid: the cover stays on.
        let closed = select_outputs(["DSI-1", "DSI-2"], &names(&["DSI-2"]), true);
        assert_eq!(closed.lit, names(&["DSI-2"]));
        assert_eq!(closed.unlit, ["DSI-1"]);
        assert_eq!(
            closed.policy,
            OutputPolicy::Fallback {
                output: "DSI-2".to_owned()
            }
        );

        // The primary inner panel is DSI-1 regardless of connector order.
        let reversed = select_outputs(["DSI-2", "DSI-1"], &names(&["DSI-2"]), true);
        assert_eq!(reversed.lit, names(&["DSI-2"]));
        assert_eq!(
            reversed.policy,
            OutputPolicy::Fallback {
                output: "DSI-2".to_owned()
            }
        );

        // The visible panel is preferred to a disabled external display too.
        let open_docked = select_outputs(
            ["DSI-1", "DSI-2", "DP-1"],
            &names(&["DSI-1", "DP-1"]),
            false,
        );
        assert_eq!(open_docked.lit, names(&["DSI-1"]));
        assert_eq!(open_docked.unlit, ["DSI-2", "DP-1"]);

        let closed_docked = select_outputs(
            ["DSI-1", "DSI-2", "DP-1"],
            &names(&["DSI-2", "DP-1"]),
            true,
        );
        assert_eq!(closed_docked.lit, names(&["DSI-2"]));
        assert_eq!(closed_docked.unlit, ["DSI-1", "DP-1"]);
    }

    #[test]
    fn flip_clamshell_docked_keeps_the_visible_panel_and_desk_lit() {
        let open = select_outputs(["DSI-1", "DSI-2", "DP-1"], &names(&[]), false);
        assert_eq!(open.lit, names(&["DP-1", "DSI-1"]));
        assert_eq!(open.unlit, ["DSI-2"]);
        assert_eq!(
            open.policy,
            OutputPolicy::Clamshell {
                covered: vec!["DSI-2".to_owned()]
            }
        );

        let closed = select_outputs(["DSI-1", "DSI-2", "DP-1"], &names(&[]), true);
        assert_eq!(closed.lit, names(&["DP-1", "DSI-2"]));
        assert_eq!(closed.unlit, ["DSI-1"]);
        assert_eq!(
            closed.policy,
            OutputPolicy::Clamshell {
                covered: vec!["DSI-1".to_owned()]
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
            for lid_closed in [false, true] {
                let selection = select_outputs(outputs, &disabled, lid_closed);
                let covered = if lid_closed { "DSI-1" } else { "DSI-2" };
                let visible = if lid_closed { "DSI-2" } else { "DSI-1" };
                let lit_dsi = selection
                    .lit
                    .iter()
                    .filter(|name| name.starts_with("DSI-"))
                    .count();
                assert!(lit_dsi <= 1, "mask {mask} lid {lid_closed}: {selection:?}");
                assert!(
                    !selection.lit.contains(covered),
                    "mask {mask} lid {lid_closed}: covered {covered} lit: {selection:?}"
                );
                if !selection.lit.contains("DP-1") {
                    assert!(
                        selection.lit.contains(visible),
                        "mask {mask} lid {lid_closed}: no visible display lit: {selection:?}"
                    );
                }
            }
        }
    }

    #[test]
    fn flip_clamshell_reconcile_preserves_preferences_without_darkening_the_visible_panel() {
        // Turning the hidden inner panel on while closed changes no saved
        // preference, and the cover stays lit as the fallback.
        let reconciled = reconcile_disabled_outputs(
            &["DSI-1", "DSI-2"],
            &names(&["DSI-2"]),
            true,
            |name| name == "DSI-1",
        );
        assert_eq!(reconciled, names(&["DSI-2"]));
        let selection = select_outputs(["DSI-1", "DSI-2"], &reconciled, true);
        assert_eq!(selection.lit, names(&["DSI-2"]));

        // Turning the hidden cover panel on while open likewise keeps the
        // inner panel lit and the saved preference unchanged.
        let reconciled = reconcile_disabled_outputs(
            &["DSI-1", "DSI-2"],
            &names(&["DSI-1"]),
            false,
            |name| name == "DSI-2",
        );
        assert_eq!(reconciled, names(&["DSI-1"]));
        let selection = select_outputs(["DSI-1", "DSI-2"], &reconciled, false);
        assert_eq!(selection.lit, names(&["DSI-1"]));
    }
}
