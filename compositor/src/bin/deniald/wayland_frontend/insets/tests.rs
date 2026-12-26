//! Isolated protocol tests; no compositor session, renderer or client UI.

use super::*;
use smithay::reexports::wayland_protocols::xdg::shell::server::xdg_wm_base::XdgWmBase;
use smithay::reexports::wayland_server::backend::ClientData;
use smithay::reexports::wayland_server::protocol::wl_compositor::WlCompositor;
use smithay::wayland::GlobalData;
use smithay::wayland::shell::xdg::XdgWmBaseUserData;
use std::io::{ErrorKind, Read, Write};
use std::os::unix::net::UnixStream;

struct TestCompositor {
    compositor: CompositorState,
    xdg_shell: XdgShellState,
    toplevel: Option<ToplevelSurface>,
}

#[derive(Default)]
struct TestClient(CompositorClientState);
impl ClientData for TestClient {}

impl CompositorHandler for TestCompositor {
    fn compositor_state(&mut self) -> &mut CompositorState {
        &mut self.compositor
    }

    fn client_compositor_state<'a>(&self, client: &'a Client) -> &'a CompositorClientState {
        &client.get_data::<TestClient>().unwrap().0
    }

    fn commit(&mut self, _: &WlSurface) {}
}

impl XdgShellHandler for TestCompositor {
    fn xdg_shell_state(&mut self) -> &mut XdgShellState {
        &mut self.xdg_shell
    }

    fn new_toplevel(&mut self, surface: ToplevelSurface) {
        self.toplevel = Some(surface);
    }

    fn new_popup(&mut self, _: PopupSurface, _: PositionerState) {
        unreachable!()
    }

    fn grab(&mut self, _: PopupSurface, _: wl_seat::WlSeat, _: Serial) {
        unreachable!()
    }

    fn reposition_request(&mut self, _: PopupSurface, _: PositionerState, _: u32) {
        unreachable!()
    }
}

smithay::delegate_dispatch2!(TestCompositor);

struct Fixture {
    display: Display<TestCompositor>,
    state: TestCompositor,
    socket: UnixStream,
    compositor_id: u32,
    shell_id: u32,
}

impl Fixture {
    fn new(version: u32) -> Self {
        let display = Display::new().unwrap();
        let mut handle = display.handle();
        let state = TestCompositor {
            compositor: CompositorState::new::<TestCompositor>(&handle),
            xdg_shell: XdgShellState::new::<TestCompositor>(&handle),
            toplevel: None,
        };
        let (socket, server) = UnixStream::pair().unwrap();
        socket.set_nonblocking(true).unwrap();
        let client = handle
            .insert_client(server, Arc::new(TestClient::default()))
            .unwrap();
        let compositor = client
            .create_resource::<WlCompositor, _, TestCompositor>(&handle, 6, GlobalData)
            .unwrap();
        let shell = client
            .create_resource::<XdgWmBase, _, TestCompositor>(
                &handle,
                version,
                XdgWmBaseUserData::default(),
            )
            .unwrap();
        let mut fixture = Self {
            display,
            state,
            socket,
            compositor_id: compositor.id().protocol_id(),
            shell_id: shell.id().protocol_id(),
        };
        // wl_compositor.create_surface(2), xdg_wm_base.get_xdg_surface(3, 2),
        // xdg_surface.get_toplevel(4). No registry/client library is needed.
        fixture.request(compositor.id().protocol_id(), 0, &[2]);
        fixture.request(shell.id().protocol_id(), 2, &[3, 2]);
        fixture.request(3, 1, &[4]);
        assert!(fixture.state.toplevel.is_some());
        fixture.events();
        fixture
    }

    fn request(&mut self, object: u32, opcode: u32, args: &[u32]) {
        let header = ((8 + args.len() as u32 * 4) << 16) | opcode;
        for word in [object, header].iter().chain(args) {
            self.socket.write_all(&word.to_ne_bytes()).unwrap();
        }
        self.display.dispatch_clients(&mut self.state).unwrap();
    }

    fn toplevel(&self) -> &ToplevelSurface {
        self.state.toplevel.as_ref().unwrap()
    }

    fn configure(&mut self, size: (i32, i32)) -> Vec<Vec<u32>> {
        configure_mobile_toplevel(self.toplevel(), size.into(), false);
        self.events()
    }

    fn events(&mut self) -> Vec<Vec<u32>> {
        self.display.flush_clients().unwrap();
        let mut bytes = Vec::new();
        let mut buffer = [0; 4096];
        loop {
            match self.socket.read(&mut buffer) {
                Ok(0) => break,
                Ok(count) => bytes.extend_from_slice(&buffer[..count]),
                Err(error) if error.kind() == ErrorKind::WouldBlock => break,
                Err(error) => panic!("reading protocol events: {error}"),
            }
        }
        let words: Vec<u32> = bytes
            .chunks_exact(4)
            .map(|word| u32::from_ne_bytes(word.try_into().unwrap()))
            .collect();
        let mut events = Vec::new();
        let mut offset = 0;
        while offset < words.len() {
            let len = (words[offset + 1] >> 16) as usize / 4;
            assert!(len >= 2 && offset + len <= words.len());
            events.push(words[offset..offset + len].to_vec());
            offset += len;
        }
        events
    }
}

const EDGES: [xdg_toplevel::State; 4] = [
    xdg_toplevel::State::TiledLeft,
    xdg_toplevel::State::TiledRight,
    xdg_toplevel::State::TiledTop,
    xdg_toplevel::State::TiledBottom,
];

#[test]
fn desktop_transition_releases_mobile_edges_and_allows_live_resize() {
    let mut fixture = Fixture::new(2);
    fixture.configure((1200, 752));
    configure_desktop_toplevel(
        fixture.toplevel(),
        (900, 620).into(),
        WindowPlacementState::default(),
    );
    let events = fixture.events();
    let event = configure_event(&events);
    assert_eq!(&event[2..5], &[900, 620, 0]);
    let serial = events.iter().find(|event| event[0] == 3).unwrap()[2];
    fixture.request(3, 4, &[serial]);
    fixture.request(2, 6, &[]);

    let window = Window::new_wayland_window(fixture.toplevel().clone());
    let managed = ManagedWindow::new(&window).unwrap();
    managed.prepare_interactive_resize((850, 580).into(), false);
    let events = fixture.events();
    let event = configure_event(&events);
    assert_eq!(&event[2..4], &[850, 580]);
    assert!(event[5..].contains(&(xdg_toplevel::State::Resizing as u32)));
    for edge in EDGES {
        assert!(!event[5..].contains(&(edge as u32)));
    }
}

#[test]
fn mobile_only_window_centers_inside_the_desktop_work_area() {
    let bounds = Rectangle::new((102, 52).into(), (1196, 696).into());
    let geometry = initial_desktop_geometry((900, 620).into(), bounds);
    assert_eq!(
        geometry,
        Rectangle::new((250, 90).into(), (900, 620).into())
    );
    assert_eq!(initial_desktop_geometry((1200, 752).into(), bounds), bounds);
}

fn configure_event(events: &[Vec<u32>]) -> &Vec<u32> {
    events
        .iter()
        .find(|event| event[0] == 4 && event[1] & 0xffff == 0)
        .expect("xdg_toplevel.configure")
}

#[test]
fn initial_configure_sets_exact_size_and_all_tiled_edges() {
    let mut fixture = Fixture::new(2);
    let events = fixture.configure((360, 752));
    let event = configure_event(&events);
    assert_eq!(&event[2..5], &[360, 752, 16]);
    assert_eq!(&event[5..], &EDGES.map(|edge| edge as u32));
}

#[test]
fn full_screen_request_is_kept_and_its_release_clears_it() {
    let mut fixture = Fixture::new(2);
    fixture.configure((1600, 2261));
    configure_mobile_toplevel(fixture.toplevel(), (1600, 2261).into(), true);
    let events = fixture.events();
    let event = configure_event(&events);
    assert!(event[5..].contains(&(xdg_toplevel::State::Fullscreen as u32)));
    let events = fixture.configure((1600, 2213));
    let event = configure_event(&events);
    assert_eq!(&event[2..4], &[1600, 2213]);
    assert!(!event[5..].contains(&(xdg_toplevel::State::Fullscreen as u32)));
}

#[test]
fn unchanged_size_repairs_states_and_preserves_unrelated_pending_bits() {
    let mut fixture = Fixture::new(2);
    let toplevel = fixture.toplevel();
    toplevel.with_pending_state(|pending| {
        pending.size = Some((360, 752).into());
        pending.states.set(xdg_toplevel::State::Fullscreen);
        pending.states.set(xdg_toplevel::State::Maximized);
        pending.states.set(xdg_toplevel::State::Activated);
    });
    toplevel.send_pending_configure().unwrap();
    fixture.events();
    fixture.toplevel().with_pending_state(|pending| {
        pending.states.set(xdg_toplevel::State::Resizing);
        pending.bounds = Some((400, 800).into());
    });
    let events = fixture.configure((360, 752));
    let event = configure_event(&events);
    assert_eq!(&event[2..4], &[360, 752]);
    let states = &event[5..];
    for state in EDGES.into_iter().chain([
        xdg_toplevel::State::Activated,
        xdg_toplevel::State::Resizing,
    ]) {
        assert!(states.contains(&(state as u32)));
    }
    assert!(!states.contains(&(xdg_toplevel::State::Fullscreen as u32)));
    assert!(!states.contains(&(xdg_toplevel::State::Maximized as u32)));
    fixture.toplevel().with_pending_state(|pending| {
        assert_eq!(pending.bounds, Some((400, 800).into()));
    });
    assert!(fixture.configure((360, 752)).is_empty());
}

#[test]
fn correct_sent_pending_and_acked_states_do_not_churn() {
    let mut fixture = Fixture::new(2);
    let events = fixture.configure((360, 752));
    let serial = events.iter().find(|event| event[0] == 3).unwrap()[2];
    // Correct last-sent state, even before ACK, needs no repeated configure.
    assert!(fixture.configure((360, 752)).is_empty());
    // with_pending_state may leave an equal server_pending behind; it must
    // still compare equal and never force another configure.
    assert!(fixture.configure((360, 752)).is_empty());
    fixture.request(3, 4, &[serial]);
    assert!(fixture.configure((360, 752)).is_empty());
    // Also exercise pending-but-not-sent mobile state on an existing client.
    fixture.toplevel().with_pending_state(|pending| {
        pending.states.unset(xdg_toplevel::State::TiledTop);
    });
    fixture.toplevel().send_pending_configure().unwrap();
    fixture.events();
    fixture.toplevel().with_pending_state(|pending| {
        for edge in EDGES {
            pending.states.set(edge);
        }
    });
    configure_event(&fixture.configure((360, 752)));
    assert!(fixture.configure((360, 752)).is_empty());
}

#[test]
fn legacy_client_filters_tiled_edges_without_configure_churn() {
    let mut fixture = Fixture::new(1);
    fixture.toplevel().with_pending_state(|pending| {
        pending.states.set(xdg_toplevel::State::Activated);
    });
    let events = fixture.configure((360, 752));
    let event = configure_event(&events);
    assert_eq!(&event[2..5], &[360, 752, 4]);
    assert_eq!(&event[5..], &[xdg_toplevel::State::Activated as u32]);
    // Internally the complete state is retained; filtering only affects wire
    // encoding, so legacy clients do not cause perpetual reconciliation.
    assert!(fixture.configure((360, 752)).is_empty());
}

#[test]
fn self_managed_inset_size_is_not_reduced_by_state_reconciliation() {
    let mut fixture = Fixture::new(2);
    let root = fixture.toplevel().wl_surface();
    with_states(root, |states| {
        states
            .data_map
            .insert_if_missing_threadsafe(|| SelfManagedInsets);
    });
    assert!(self_managed(root));
    let events = fixture.configure((360, 800));
    let event = configure_event(&events);
    assert_eq!(&event[2..4], &[360, 800]);
    assert_eq!(&event[5..], &EDGES.map(|edge| edge as u32));
}

#[test]
fn dialog_keeps_parent_and_receives_mobile_states_and_size() {
    let mut fixture = Fixture::new(2);
    let parent = fixture.toplevel().clone();
    fixture.request(fixture.compositor_id, 0, &[5]);
    fixture.request(fixture.shell_id, 2, &[6, 5]);
    fixture.request(6, 1, &[7]);
    fixture.request(7, 1, &[4]); // xdg_toplevel.set_parent
    let dialog = fixture.toplevel();
    assert_eq!(dialog.parent().as_ref(), Some(parent.wl_surface()));
    configure_mobile_toplevel(dialog, (360, 752).into(), false);
    assert_eq!(dialog.parent().as_ref(), Some(parent.wl_surface()));
    let events = fixture.events();
    let event = events.iter().find(|event| event[0] == 7).unwrap();
    assert_eq!(&event[2..4], &[360, 752]);
    assert_eq!(&event[5..], &EDGES.map(|edge| edge as u32));
    assert!(fixture.configure((360, 752)).is_empty());
}

#[test]
fn system_insets_cover_only_the_bars_over_the_surface() {
    // A self-managed surface spans the status strip and must avoid it itself.
    assert_eq!(mobile_system_insets(true, false, (0, 0, 0, 0)), (48, 24));
    // An ordinary window is configured below the status strip: the status bar
    // covers none of its surface, while the home pill still lies over it.
    assert_eq!(mobile_system_insets(false, false, (0, 0, 0, 0)), (0, 24));
    // A window resized above the keyboard ends where the keyboard starts.
    assert_eq!(mobile_system_insets(false, true, (0, 0, 0, 0)), (0, 0));
    // Portrait cover panel (left/right camera column) moves the top status row
    // into the side camera header, so even a self-managed app has no top bar.
    assert_eq!(mobile_system_insets(true, false, (0, 0, 398, 0)), (0, 24));
    assert_eq!(mobile_system_insets(true, false, (398, 0, 0, 0)), (0, 24));
    // Top camera strip pushes the window completely clear of the top bar.
    assert_eq!(mobile_system_insets(true, false, (0, 398, 0, 0)), (0, 24));
    // Bottom camera strip pushes the window clear of the home pill while
    // keeping the top status bar active for a self-managed window.
    assert_eq!(mobile_system_insets(true, false, (0, 0, 0, 398)), (48, 0));
    assert_eq!(mobile_system_insets(false, false, (0, 0, 0, 398)), (0, 0));
}

#[test]
fn cover_camera_cutout_follows_all_eight_transform_variants() {
    // Physical MIX Flip 2 (bixi) 1208x1392 cover panel with 33% default strip
    // (`398/1208 ≈ 32.95%`). Closed upright handheld uses Transform::_180 via
    // `output_topology::cover_panel_rotation`, putting the dual cameras on the
    // logical right edge; native left edge maps through native_to_logical for
    // all 8 Smithay Transform variants.
    let cases = [
        (Transform::Normal, (1208, 1392), (399, 0, 0, 0)),
        (Transform::Flipped180, (1208, 1392), (399, 0, 0, 0)),
        (Transform::_90, (1392, 1208), (0, 399, 0, 0)),
        (Transform::Flipped90, (1392, 1208), (0, 399, 0, 0)),
        (Transform::_180, (1208, 1392), (0, 0, 399, 0)),
        (Transform::Flipped, (1208, 1392), (0, 0, 399, 0)),
        (Transform::_270, (1392, 1208), (0, 0, 0, 399)),
        (Transform::Flipped270, (1392, 1208), (0, 0, 0, 399)),
    ];
    for (transform, size, expected) in cases {
        assert_eq!(
            cover_camera_cutout_insets_with("DSI-2", size.into(), transform, None, None),
            expected,
            "transform {transform:?}"
        );
    }
}

#[test]
fn cover_camera_cutout_ignores_non_cover_outputs() {
    for output_name in ["DSI-1", "DP-1", "HDMI-A-1", "eDP-1", ""] {
        for transform in [
            Transform::Normal,
            Transform::_90,
            Transform::_180,
            Transform::_270,
        ] {
            assert_eq!(
                cover_camera_cutout_insets_with(
                    output_name,
                    (1208, 1392).into(),
                    transform,
                    Some("right"),
                    Some("33"),
                ),
                (0, 0, 0, 0),
                "output {output_name} transform {transform:?}"
            );
        }
    }
}

#[test]
fn cover_camera_cutout_env_overrides_are_case_insensitive_and_bounded() {
    let size = Size::from((1000, 800));
    // Explicit edge overrides (case-insensitive + whitespace).
    assert_eq!(
        cover_camera_cutout_insets_with("DSI-2", size, Transform::Normal, Some(" Right "), None),
        (0, 0, 330, 0)
    );
    assert_eq!(
        cover_camera_cutout_insets_with("DSI-2", size, Transform::_180, Some("TOP"), Some("25%")),
        (0, 200, 0, 0)
    );
    assert_eq!(
        cover_camera_cutout_insets_with("DSI-2", size, Transform::_180, Some("bottom"), Some("40")),
        (0, 0, 0, 320)
    );
    assert_eq!(
        cover_camera_cutout_insets_with("DSI-2", size, Transform::_180, Some("left"), Some("30")),
        (300, 0, 0, 0)
    );
    // `none` disables the cutout completely.
    assert_eq!(
        cover_camera_cutout_insets_with("DSI-2", size, Transform::_180, Some("NONE"), Some("33")),
        (0, 0, 0, 0)
    );
    // `auto` or invalid edge falls back to transform-derived edge.
    assert_eq!(
        cover_camera_cutout_insets_with("DSI-2", size, Transform::_180, Some("auto"), None),
        (0, 0, 330, 0)
    );
    assert_eq!(
        cover_camera_cutout_insets_with(
            "DSI-2",
            size,
            Transform::Normal,
            Some("diagonal"),
            Some("not-a-number"),
        ),
        (330, 0, 0, 0)
    );
    // Percentage clamps to [0, 80] and rejects NaN / infinity.
    assert_eq!(
        cover_camera_cutout_insets_with("DSI-2", size, Transform::_180, None, Some("99")),
        (0, 0, 800, 0)
    );
    assert_eq!(
        cover_camera_cutout_insets_with("DSI-2", size, Transform::_180, None, Some("-5")),
        (0, 0, 0, 0)
    );
    assert_eq!(
        cover_camera_cutout_insets_with("DSI-2", size, Transform::_180, None, Some("NaN")),
        (0, 0, 330, 0)
    );
    // Double trailing `%` is invalid and falls back to default 33.0% (matching Dart).
    assert_eq!(
        cover_camera_cutout_insets_with("DSI-2", size, Transform::_180, None, Some("25%%")),
        (0, 0, 330, 0)
    );
    // Tiny positive percentage that rounds to 0px yields zero cutout and ordinary status inset.
    let tiny_cutout = cover_camera_cutout_insets_with(
        "DSI-2",
        Size::from((402, 464)),
        Transform::_180,
        None,
        Some("0.01"),
    );
    assert_eq!(tiny_cutout, (0, 0, 0, 0));
    assert_eq!(
        mobile_safe_insets((402, 464).into(), tiny_cutout, false),
        (0, 48, 0, 0)
    );
}

#[test]
fn mobile_safe_insets_and_rect_cover_ordinary_and_fullscreen_rotations() {
    // Non-cover output: ordinary reserves 48px status top, fullscreen reserves 0.
    assert_eq!(
        mobile_safe_insets((1080, 2400).into(), (0, 0, 0, 0), false),
        (0, 48, 0, 0)
    );
    assert_eq!(
        mobile_safe_insets((1080, 2400).into(), (0, 0, 0, 0), true),
        (0, 0, 0, 0)
    );

    // Portrait cover (right camera): top status bar moves into side camera safe
    // zone, so both ordinary and fullscreen windows use full column height.
    let right_cutout = (0, 0, 399, 0);
    assert_eq!(
        mobile_safe_insets((1208, 1392).into(), right_cutout, false),
        (0, 0, 399, 0)
    );
    assert_eq!(
        mobile_safe_insets((1208, 1392).into(), right_cutout, true),
        (0, 0, 399, 0)
    );
    let rect = inset_output_rectangle(
        Rectangle::new((100, 50).into(), (1208, 1392).into()),
        mobile_safe_insets((1208, 1392).into(), right_cutout, false),
    );
    assert_eq!(rect, Rectangle::new((100, 50).into(), (809, 1392).into()));

    // Portrait inverted cover (left camera): shifted right past camera column.
    let left_cutout = (399, 0, 0, 0);
    let rect = inset_output_rectangle(
        Rectangle::new((100, 50).into(), (1208, 1392).into()),
        mobile_safe_insets((1208, 1392).into(), left_cutout, false),
    );
    assert_eq!(rect, Rectangle::new((499, 50).into(), (809, 1392).into()));

    // Landscape top camera: top inset is full 399px camera band (> 48px status).
    let top_cutout = (0, 399, 0, 0);
    assert_eq!(
        mobile_safe_insets((1392, 1208).into(), top_cutout, false),
        (0, 399, 0, 0)
    );
    assert_eq!(
        mobile_safe_insets((1392, 1208).into(), top_cutout, true),
        (0, 399, 0, 0)
    );

    // Landscape bottom camera: ordinary reserves top status bar + bottom camera,
    // fullscreen reserves only bottom camera.
    let bottom_cutout = (0, 0, 0, 399);
    assert_eq!(
        mobile_safe_insets((1392, 1208).into(), bottom_cutout, false),
        (0, 48, 0, 399)
    );
    assert_eq!(
        mobile_safe_insets((1392, 1208).into(), bottom_cutout, true),
        (0, 0, 0, 399)
    );
}
