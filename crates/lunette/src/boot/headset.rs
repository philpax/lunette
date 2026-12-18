//! Reports an XR startup request that reaches the desktop simulator instead.

use lunette_lovr::raw;
use mlua::{FromLua, Lua, Table, Value};
use tracing::warn;

use crate::runtime_probe::{Backend, Finding, RuntimeProbe};

pub(super) fn report_fallback(
    lua: &Lua,
    headset_loaded: bool,
    has_session: bool,
    runtimes: Option<&dyn RuntimeProbe>,
) -> mlua::Result<()> {
    if !headset_loaded || has_session {
        return Ok(());
    }
    let Some(backends) = requested_backends(lua)? else {
        return Ok(());
    };

    let findings: Vec<(Backend, Finding)> = runtimes
        .map(|runtimes| {
            backends
                .iter()
                .map(|&backend| (backend, runtimes.probe(backend)))
                .collect()
        })
        .unwrap_or_default();
    warn!(
        "headset: the configuration requested XR, but no XR session started; \
         running in the desktop simulator instead. {}",
        explain(&findings)
    );
    Ok(())
}

/// The general causes apply only when some runtime could have been reached.
fn explain(findings: &[(Backend, Finding)]) -> String {
    let mut sentences: Vec<String> = findings
        .iter()
        .map(|(backend, finding)| format!("{backend}: {finding}"))
        .collect();
    if findings.is_empty()
        || findings
            .iter()
            .any(|(_, finding)| matches!(finding, Finding::Loads { .. }))
    {
        sentences.push(
            "possible causes include an unavailable runtime or headset, a runtime that refused \
             the session, or insufficient GPU memory"
                .to_owned(),
        );
    }
    sentences.join("; ")
}

/// The backends LÖVR tries at startup, or `None` when the configuration does not request XR.
fn requested_backends(lua: &Lua) -> mlua::Result<Option<&'static [Backend]>> {
    // SAFETY: `exec_raw` protects the registry read and restores the stack. `luax_pushconf`
    // only pushes the resolved configuration; it does not initialize any native module.
    let configuration: Option<Table> =
        unsafe { lua.exec_raw((), |state| raw::luax_pushconf(state.cast()))? };
    let Some(configuration) = configuration else {
        return Ok(None);
    };

    let modules: Table = configuration.get("modules")?;
    if !truthy(modules.get("headset")?) {
        return Ok(None);
    }

    match configuration.get("headset")? {
        Value::Nil | Value::Boolean(false) => Ok(Some(&[Backend::OpenXr])),
        value => {
            let headset = Table::from_lua(value, lua)?;
            // These are boot.lua's connection and start conditions, not the module parser's defaults.
            if !truthy(headset.get("connect")?) || !truthy(headset.get("start")?) {
                return Ok(None);
            }
            // The module parser has already rejected unknown names, and an absent one means OpenXR.
            let backend: Option<String> = headset.get("backend")?;
            Ok(Some(match backend.as_deref() {
                Some("openvr") => &[Backend::OpenVr],
                Some("auto") if truthy(headset.get("overlay")?) => {
                    &[Backend::OpenXr, Backend::OpenVr]
                }
                _ => &[Backend::OpenXr],
            }))
        }
    }
}

fn truthy(value: Value) -> bool {
    !matches!(value, Value::Nil | Value::Boolean(false))
}

#[cfg(test)]
mod tests {
    #![expect(
        clippy::expect_used,
        reason = "a failed expectation is how a test reports a failure; the ban is on production code"
    )]

    use std::cell::RefCell;

    use mlua::Table;
    use pretty_assertions::assert_eq;

    use super::*;
    use crate::log_capture::Logs;

    fn configured(configuration: &str) -> Lua {
        let lua = Lua::new();
        let config: Table = lua
            .load(configuration)
            .eval()
            .expect("the resolved configuration");
        lua.set_named_registry_value("_lovrconf", config)
            .expect("LÖVR's resolved configuration registry entry");
        lua
    }

    const XR: &str =
        "return { modules = { headset = true }, headset = { connect = true, start = true } }";

    #[test]
    fn a_requested_headset_without_a_session_reports_the_simulator_and_possible_causes() {
        let lua = configured(XR);
        let logs = Logs::capture(|| {
            report_fallback(&lua, true, false, None).expect("the startup report");
        });

        assert_eq!(logs.mentioning("WARN"), 1);
        assert_eq!(logs.mentioning("desktop simulator"), 1);
        assert_eq!(logs.mentioning("possible causes"), 1);
    }

    /// Answers every probe, and records which backends were asked about.
    struct Probe {
        openxr: Finding,
        openvr: Finding,
        asked: RefCell<Vec<Backend>>,
    }

    impl Probe {
        fn new(openxr: Finding, openvr: Finding) -> Self {
            Self {
                openxr,
                openvr,
                asked: RefCell::default(),
            }
        }
    }

    impl RuntimeProbe for Probe {
        fn probe(&self, backend: Backend) -> Finding {
            self.asked.borrow_mut().push(backend);
            match backend {
                Backend::OpenXr => self.openxr.clone(),
                Backend::OpenVr => self.openvr.clone(),
            }
        }
    }

    fn unloadable(reason: &str) -> Finding {
        Finding::Unloadable {
            library: "/opt/runtime.so".into(),
            reason: reason.to_owned(),
        }
    }

    const OVERLAY: &str = "return { modules = { headset = true }, \
         headset = { connect = true, start = true, backend = 'auto', overlay = true } }";

    #[test]
    fn unloadable_runtimes_report_the_linkers_reasons_instead_of_general_causes() {
        let lua = configured(OVERLAY);
        let probe = Probe::new(
            unloadable("undefined symbol: example"),
            unloadable("version `GLIBC_9.99' not found"),
        );
        let logs = Logs::capture(|| {
            report_fallback(&lua, true, false, Some(&probe)).expect("the startup report");
        });
        assert_eq!(logs.mentioning("WARN"), 1);
        assert_eq!(
            logs.mentioning(
                "openxr: the runtime library /opt/runtime.so cannot be loaded: undefined symbol: example"
            ),
            1
        );
        assert_eq!(
            logs.mentioning(
                "openvr: the runtime library /opt/runtime.so cannot be loaded: version `GLIBC_9.99' not found"
            ),
            1
        );
        assert_eq!(logs.mentioning("possible causes"), 0);
    }

    #[test]
    fn a_loadable_runtime_keeps_the_general_causes() {
        let lua = configured(OVERLAY);
        let probe = Probe::new(
            Finding::Loads {
                library: "/opt/runtime.so".into(),
            },
            Finding::Unregistered,
        );
        let logs = Logs::capture(|| {
            report_fallback(&lua, true, false, Some(&probe)).expect("the startup report");
        });
        assert_eq!(
            logs.mentioning("openxr: the runtime library /opt/runtime.so loads"),
            1
        );
        assert_eq!(
            logs.mentioning("openvr: no active runtime is registered"),
            1
        );
        assert_eq!(logs.mentioning("possible causes"), 1);
    }

    #[test]
    fn only_the_backends_lovr_tries_are_probed() {
        for (headset, expected) in [
            ("", vec![Backend::OpenXr]),
            ("backend = 'openxr', overlay = true", vec![Backend::OpenXr]),
            ("backend = 'auto', overlay = false", vec![Backend::OpenXr]),
            // LÖVR accepts an overlay order in place of `true`.
            (
                "backend = 'auto', overlay = 0",
                vec![Backend::OpenXr, Backend::OpenVr],
            ),
            ("backend = 'openvr', overlay = true", vec![Backend::OpenVr]),
        ] {
            let lua = configured(&format!(
                "return {{ modules = {{ headset = true }}, \
                 headset = {{ connect = true, start = true, {headset} }} }}"
            ));
            let probe = Probe::new(Finding::Unregistered, Finding::Unregistered);
            report_fallback(&lua, true, false, Some(&probe)).expect("the startup report");
            assert_eq!(*probe.asked.borrow(), expected, "{headset}");
        }
    }

    #[test]
    fn a_started_session_or_intentional_simulation_probes_nothing() {
        let probe = Probe::new(Finding::Unregistered, Finding::Unregistered);
        report_fallback(&configured(XR), true, true, Some(&probe)).expect("the startup report");
        report_fallback(
            &configured("return { modules = { headset = true }, headset = { connect = false } }"),
            true,
            false,
            Some(&probe),
        )
        .expect("the startup report");
        assert_eq!(*probe.asked.borrow(), []);
    }

    #[test]
    fn inherited_configuration_fields_can_request_xr() {
        for configuration in [
            r#"
                return {
                    modules = { headset = true },
                    headset = setmetatable({}, { __index = { connect = true, start = true } }),
                }
            "#,
            r#"
                return setmetatable({}, { __index = {
                    modules = { headset = true },
                    headset = { connect = true, start = true },
                } })
            "#,
        ] {
            let lua = configured(configuration);
            let logs = Logs::capture(|| {
                report_fallback(&lua, true, false, None).expect("the startup report");
            });
            assert_eq!(logs.mentioning("desktop simulator"), 1, "{configuration}");
        }
    }

    #[test]
    fn inherited_configuration_fields_can_select_intentional_simulation() {
        for configuration in [
            r#"
                return setmetatable({ modules = { headset = true } }, { __index = {
                    headset = { connect = false, start = true },
                } })
            "#,
            r#"
                return {
                    modules = { headset = true },
                    headset = setmetatable({ start = true }, { __index = { connect = false } }),
                }
            "#,
        ] {
            let lua = configured(configuration);
            let logs = Logs::capture(|| {
                report_fallback(&lua, true, false, None).expect("the startup report");
            });
            assert_eq!(logs.mentioning("headset:"), 0, "{configuration}");
        }
    }

    #[test]
    fn a_configuration_metamethod_error_is_returned_without_reporting_a_fallback() {
        let lua = configured(
            r#"
            return setmetatable({}, { __index = function()
                error('configuration lookup failed')
            end })
        "#,
        );
        let logs = Logs::capture(|| {
            let error = report_fallback(&lua, true, false, None)
                .expect_err("the configuration lookup raises an error");
            assert!(error.to_string().contains("configuration lookup failed"));
        });
        assert_eq!(logs.mentioning("headset:"), 0);
    }

    #[test]
    fn intentional_simulation_deferred_startup_and_a_started_session_do_not_report_a_fallback() {
        const ENABLED: &str =
            "return { modules = { headset = true }, headset = { connect = true, start = true } }";

        // The configuration, whether the headset module loaded, and whether a session started.
        for (configuration, loaded, started) in [
            (
                Some(
                    "return { modules = { headset = false }, headset = { connect = true, start = true } }",
                ),
                true,
                false,
            ),
            (
                Some("return { modules = {}, headset = { connect = true, start = true } }"),
                true,
                false,
            ),
            (
                Some(
                    "return { modules = { headset = true }, headset = { connect = false, start = true } }",
                ),
                true,
                false,
            ),
            (
                Some(
                    "return { modules = { headset = true }, headset = { connect = true, start = false } }",
                ),
                true,
                false,
            ),
            (
                Some("return { modules = { headset = true }, headset = {} }"),
                true,
                false,
            ),
            // The session started, so there is no fallback to report.
            (Some(ENABLED), true, true),
            // The module never loaded, so the simulator is not what is running.
            (Some(ENABLED), false, false),
            // Startup failed before LÖVR resolved a configuration.
            (None, true, false),
        ] {
            let lua = configuration.map_or_else(Lua::new, configured);
            let logs = Logs::capture(|| {
                report_fallback(&lua, loaded, started, None).expect("the startup report");
            });
            assert_eq!(
                logs.mentioning("headset:"),
                0,
                "{configuration:?}, loaded {loaded}, started {started}"
            );
        }
    }

    #[test]
    fn an_absent_headset_configuration_uses_lovrs_startup_defaults() {
        for configuration in [
            "return { modules = { headset = true } }",
            "return { modules = { headset = true }, headset = false }",
        ] {
            let lua = configured(configuration);
            let logs = Logs::capture(|| {
                report_fallback(&lua, true, false, None).expect("the startup report");
            });
            assert_eq!(logs.mentioning("desktop simulator"), 1, "{configuration}");
        }
    }
}
