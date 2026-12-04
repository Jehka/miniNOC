# miniNOC formal proofs

Setup (once, in a venv): `pip install yowasp-yosys z3-solver yices-solver`

| Unit | Run | Proven for all time (BMC from reset + k-induction) | Bugs injected (`mut/`) |
|---|---|---|---|
| `rr_arbiter` (N=9) | `bash run.sh` | grant one-hot; no grant without request; work-conserving; a waiting input sees at most 8 other releases | 3, all caught by the fairness property alone |
| `output_port_ctrl` (N=9) | `bash run.sh` | stalled flit stays offered; owner fixed until eop; no interleaving; work-conserving; a waiting input sees at most 8 other packets complete (cover shows 8 is reachable, so the bound is tight) | 4, all caught |
| `noc_switch` (9 in x 10 out) | `bash run.sh` (about 3 min), `SIZE=small bash run.sh` (3x4, seconds) | S1 stalled output flit stays offered, unchanged; S2 no interleaving and framing preserved on every output; S3 every packet leaves on the output its DST_ID selects (9-15 to SINK); S4 each input's flits leave in order, none dropped or duplicated; S5 an input's flit leaves on at most one output per cycle; L1 see below | 6: five caught; m6 passes **by design** (see L1) |

From the repo root, `make formal` and `make formal-mutate` cover the first two units if you add the Makefile targets.
To check a switch bug: `MUT=mut/m1_route_decode_fv.sv EXTRA=-DNO_HELPER SIZE=small bash run.sh`.
To check switch reachability (non-vacuity): `EXTRA=-DCOVER SIZE=small bash run.sh cover`. All 4 goals are reachable at both sizes: multi-flit delivery, two outputs moving in the same cycle, a packet completing into SINK, and a mid-packet stall.

## Finding: L1, a redundant compare on the critical path
For every output o, whenever `have[o]` is set, `route[owner[o]] == o` is proven for all time. So the
`route[owner[o]] == OUT_IW'(o)` term in `noc_switch`'s `h_ready` loop never changes the result. Mutant m6
removes it, and every property still holds. That loop is the arbitration path the README names as the
73.6 MHz ceiling, so removing the term is a candidate timing improvement backed by a proof. Measure it in
Vivado before claiming any gain.

## Method notes
- The RTL is not modified. The scripts make Yosys-compatible copies: package import moved to file scope,
  `assert ... else $error` lines compiled out with `-DSYNTHESIS` (the harnesses restate them).
- **Data abstraction (switch only):** the switch looks at sop, eop and DST only, so it is proven with a
  16-bit payload and DST at [15:12] instead of 64-bit. Every flit carries the environment's source ID and
  sequence number, which is how S4 checks order, loss and duplication.
- The helper invariants (J*, K*) exist only to make induction go through; they are not claims.
- Solvers: z3 for the two small units; Yices for the switch (z3 does not finish at that size).

## Not yet proven
- **Deadlock freedom / bounded wait (S6)** for the switch. A first search shows the wait bound on the
  3x4 instance is above 4 cycles. Proving the bound needs more invariants and longer runs.
- Message-dependent deadlock across the memory request/response path (noc_top level). The single
  crossbar has no cyclic channel dependencies, so the remaining risk is protocol-level.
