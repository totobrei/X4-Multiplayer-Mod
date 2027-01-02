# Co-op Action Integrity

Work in progress for X4 Online 0.29.8. Two pilots can act on the same ship, order or inventory while one of their menus still shows an earlier state. The goal is to reject a stale action before it spends money, consumes equipment or transfers ownership. This work covers specific shared actions. It makes no general anti-cheat guarantee.

## Ship sale regression

1. Open a sale for two ships at the same yard. Record the individual quotes.
2. Have the other pilot change the cargo on one ship so its quote changes.
3. Confirm the old offer. Both ships should remain with the seller and the balance should stay unchanged.
4. Refresh the offer and confirm again. Both ships should transfer once and the seller should receive the new total once.

Use X4's own `GetTotalValue(ship, true, yard)` for each ship. The check needs no separate cargo price model. A development session with 20 energy cells removed changed the total from 1,710,174.04 to 1,709,999.64 credits. The stale confirmation had no effect and the refreshed sale completed. A matching price alone does not establish that all ships are safe to transfer. Also test a pilot aboard the second ship.

## Regression coverage

- [Build and sale](../tests/test_native_gate_ui_build.py) and [construction](../tests/test_native_gate_ui_construct.py) cover shared orders, workbench changes, money and ship transfers.
- [Trade](../tests/test_native_gate_ui_trade.py), [inventory](../tests/test_native_gate_ui_inventory.py), [menus](../tests/test_native_gate_ui_menus.py) and [replay](../tests/test_native_gate_ui_replay.py) exercise the Lua paths and refusal handling.
- [Coordination](../tests/test_coordination_replay.py) and [formation](../tests/test_formation_replay.py) cover commands affecting shared groups.
- From `src/native/rust`, run `cargo test --locked -p engine --lib presentation::ui::menus::ui_build`. Linux test support has a separate check with `cargo test --locked -p cstubs --test linux_read`.

The interaction inventory covers 68 groups. At least one in-game conflict was observed in 20 groups. Another 26 have partial evidence, 15 remain open, six define scope and one has only a pre-fix observation. The latest main shield change still needs a two-player game check. Other shield groups, turrets and engines require separate coverage.
