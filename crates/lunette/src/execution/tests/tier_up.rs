use std::num::NonZeroU32;

use mlua::Lua;

use super::*;

const PROBE: &str = "return function(probe: () -> boolean): boolean return probe() end";

#[test]
fn a_function_promotes_after_its_threshold_and_its_closures_enter_native_code() {
    with_tiered(4, |lua| {
        for loader in [Loader::C, Loader::Mlua] {
            let function = returned(&lua, loader, PROBE);
            for _ in 0..3 {
                assert!(!call_probe(&lua, &function));
            }
            assert_eq!(hot_queue_len(&lua).expect("the queue is readable"), 0);

            assert!(!call_probe(&lua, &function));
            assert_eq!(hot_queue_len(&lua).expect("the queue is readable"), 1);
            assert_eq!(
                promote(&lua, InstructionBudget(usize::MAX)).expect("promotion succeeds"),
                1
            );
            assert_eq!(hot_queue_len(&lua).expect("the queue is readable"), 0);
            assert!(call_probe(&lua, &function));
        }
    });
}

#[test]
fn loop_iterations_count_towards_the_threshold() {
    with_tiered(50, |lua| {
        let function = returned(
            &lua,
            Loader::C,
            "return function(probe: () -> boolean): boolean local total = 0 for index = 1, 100 do total += index end return probe() end",
        );
        assert!(!call_probe(&lua, &function));
        assert_eq!(
            promote(&lua, InstructionBudget(usize::MAX)).expect("promotion succeeds"),
            1
        );
        assert!(call_probe(&lua, &function));
    });
}

#[test]
fn the_instruction_budget_still_takes_one_function() {
    with_tiered(1, |lua| {
        let first = returned(&lua, Loader::C, PROBE);
        let second = returned(&lua, Loader::C, PROBE);
        call_probe(&lua, &first);
        call_probe(&lua, &second);
        assert_eq!(hot_queue_len(&lua).expect("the queue is readable"), 2);

        assert_eq!(
            promote(&lua, InstructionBudget(0)).expect("promotion succeeds"),
            1
        );
        assert!(call_probe(&lua, &first));
        assert!(!call_probe(&lua, &second));
        assert_eq!(
            promote(&lua, InstructionBudget(0)).expect("promotion succeeds"),
            1
        );
        assert!(call_probe(&lua, &second));
        assert_eq!(
            promote(&lua, InstructionBudget(0)).expect("an empty queue promotes nothing"),
            0
        );
    });
}

#[test]
fn leaving_tiered_mode_stops_new_functions_counting_and_keeps_queued_ones() {
    with_tiered(2, |lua| {
        let queued = returned(&lua, Loader::C, PROBE);
        call_probe(&lua, &queued);
        call_probe(&lua, &queued);
        assert_eq!(hot_queue_len(&lua).expect("the queue is readable"), 1);

        configure(&lua, ExecutionMode::NativeMarked).expect("marked execution is supported");
        let uncounted = returned(&lua, Loader::C, PROBE);
        for _ in 0..10 {
            assert!(!call_probe(&lua, &uncounted));
        }
        assert_eq!(hot_queue_len(&lua).expect("the queue is readable"), 1);
        let error = promote(&lua, InstructionBudget(usize::MAX))
            .expect_err("promotion outside tiered execution is rejected");
        assert!(
            error.to_string().contains("requires tiered execution"),
            "{error}"
        );

        configure(&lua, ExecutionMode::Tiered).expect("tiered execution is supported");
        assert_eq!(
            promote(&lua, InstructionBudget(usize::MAX)).expect("promotion succeeds"),
            1
        );
        assert!(call_probe(&lua, &queued));
        assert!(!call_probe(&lua, &uncounted));
    });
}

#[test]
fn promotion_is_rejected_outside_tiered_execution() {
    for mode in [
        ExecutionMode::Interpreter,
        ExecutionMode::Optimized,
        ExecutionMode::Native,
        ExecutionMode::NativeMarked,
    ] {
        let lua = Lua::new();
        configure(&lua, ExecutionMode::Interpreter).expect("interpreter execution is supported");
        configure_mode(&lua, mode);
        let error = promote(&lua, InstructionBudget(usize::MAX))
            .expect_err("promotion outside tiered execution is rejected");
        assert!(
            error.to_string().contains("requires tiered execution"),
            "{mode:?} {error}"
        );
        assert_eq!(hot_queue_len(&lua).expect("the queue is readable"), 0);
    }
}

#[test]
fn tier_up_parameters_outside_the_c_range_are_rejected() {
    let lua = Lua::new();
    let error = set_tier_up(
        &lua,
        TierUp {
            threshold: NonZeroU32::MAX,
            queue_capacity: NonZeroU32::MIN,
        },
    )
    .expect_err("an oversized threshold is rejected");
    assert!(error.to_string().contains("threshold exceeds"), "{error}");
}

#[test]
fn promoted_functions_keep_source_errors_and_debug_information() {
    with_tiered(1, |lua| {
        let function = returned(
            &lua,
            Loader::C,
            "local function fail(raise: boolean)\n    if raise then\n        error('promotion sentinel')\n    end\nend\nreturn fail",
        );
        function.call::<()>(false).expect("the function runs");
        assert_eq!(
            promote(&lua, InstructionBudget(usize::MAX)).expect("promotion succeeds"),
            1
        );
        let message = function
            .call::<()>(true)
            .expect_err("the promoted function raises")
            .to_string();
        assert!(message.contains("tier-up.luau:3:"), "{message}");
        assert!(message.contains("promotion sentinel"), "{message}");
        assert_eq!(function.info().line_defined, Some(1));
    });
}

#[test]
fn promotion_metrics_are_a_subset_of_the_native_totals() {
    let lua = Lua::new();
    enable_metrics(&lua).expect("metrics are enabled before configuration");
    with_tiered_vm(lua, 1, |lua| {
        let before = snapshot(&lua);
        // The chunk queues itself on entry and `returned` promotes it.
        let function = returned(&lua, Loader::C, PROBE);
        call_probe(&lua, &function);
        assert_eq!(
            promote(&lua, InstructionBudget(usize::MAX)).expect("promotion succeeds"),
            1
        );
        assert_eq!(
            promote(&lua, InstructionBudget(usize::MAX)).expect("an empty queue promotes nothing"),
            0
        );

        let after = snapshot(&lua);
        assert_monotonic(&before, &after);
        let promoted = after.hotFunctionsPromoted - before.hotFunctionsPromoted;
        assert!(promoted > 0);
        assert!(after.hotPromotionCalls > before.hotPromotionCalls);
        assert!(
            after.nativeFunctionsBound - before.nativeFunctionsBound >= promoted,
            "every promoted function is bound to native code"
        );
        assert!(after.hotPromotionCpuNs <= after.nativeCompileCpuNs);
        assert!(after.hotPromotionElapsedNs <= after.nativeCompileElapsedNs);
        if after.threadCpuClockAvailable != 0 {
            assert!(after.hotPromotionCpuNs > before.hotPromotionCpuNs);
        }
    });
}
