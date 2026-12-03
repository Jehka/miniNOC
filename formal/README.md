# miniNOC formal proofs

Needs: `pip install yowasp-yosys z3-solver`. From the repo root: `make formal` (proofs) and `make formal-mutate` (bug injection). Or from a folder: `bash run.sh`.

| Folder | Properties (all proven unbounded: BMC from reset + k-induction) | Bugs injected (mut/) |
|---|---|---|
| `rr_arbiter/` | grant one-hot; no grant without request; work-conserving; a waiting input sees at most N-1 = 8 other releases | 3 bugs, all caught by the fairness property alone |
| `output_port_ctrl/` | P1 stalled flit stays offered from the same input; P2 owner fixed until eop; P3 no interleaving; P4 no transfer without a head flit; P5 work-conserving; P6 a waiting input sees at most 8 other packets complete. Cover: the bound of 8 is reachable (tight) | 4 bugs: no lock / lock after header (P1), release per flit (P2), wrong release index (P6) |

`DUT=mut/m1.sv EXTRA=-DNO_HELPER bash run.sh` re-runs a bug with only the core properties.
Notes: the RTL is not modified. The scripts compile out your `assert ... else $error` lines (-DSYNTHESIS), and for output_port_ctrl they strip `import noc_pkg::*` (N=9 set explicitly), because open-source Yosys accepts neither. The helper invariants exist only to make induction go through; they are not claims.
Next: deadlock freedom of the full noc_switch with backpressure, then the credit-based v0.4 version.
