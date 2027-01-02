# Timing sweep: target 100 MHz (period 10.000 ns), xc7z020-1

| Version | Runs | Fmax min | Fmax median | Fmax max | Met target | Worst-path levels |
|---|---|---|---|---|---|---|
| main | 4 | 75.7 | 76.6 | 77.2 | 0/4 | 12, 13 |
| v0.4 | 4 | 106.4 | 106.9 | 107.9 | 4/4 | 8 |

| Version | Directive | WNS (ns) | Fmax (MHz) | Levels | Routing % | LUTs | FFs | Worst path |
|---|---|---|---|---|---|---|---|---|
| main | Default | -3.214 | 75.7 | 12 | 81.936 | 7836 | 4114 | `u_noc/u_sw/g_in[5].u_skid/d0_reg[52]/C` -> `u_noc/u_sw/g_in[4].u_skid/d1_reg[49]/CE` |
| main | Explore | -2.998 | 76.9 | 13 | 81.036 | 7829 | 4114 | `u_noc/u_sw/g_in[2].u_rd/open_q_reg/C` -> `u_noc/u_sw/g_in[2].u_skid/d1_reg[11]/CE` |
| main | ExtraNetDelay_high | -3.11 | 76.3 | 13 | 81.821 | 7817 | 4114 | `u_noc/u_sw/g_in[4].u_rd/open_q_reg/C` -> `u_noc/u_sw/g_in[1].u_skid/d0_reg[35]/CE` |
| main | AltSpreadLogic_high | -2.946 | 77.2 | 12 | 81.367 | 7841 | 4114 | `u_noc/u_sw/g_in[6].u_skid/d0_reg[53]/C` -> `u_noc/u_sw/g_in[3].u_skid/d1_reg[26]/CE` |
| v0.4 | Default | 0.681 | 107.3 | 8 | 78.732 | 7415 | 4772 | `u_noc/u_sw/g_in[6].u_skid/d0_reg[52]/C` -> `u_noc/u_sw/g_out[2].u_opc/owner_q_reg[1]/D` |
| v0.4 | Explore | 0.728 | 107.9 | 8 | 78.261 | 7415 | 4772 | `u_noc/u_sw/g_in[6].u_skid/d0_reg[55]/C` -> `u_noc/u_sw/g_out[2].u_opc/owner_q_reg[1]/D` |
| v0.4 | ExtraNetDelay_high | 0.623 | 106.6 | 8 | 77.745 | 7417 | 4772 | `u_noc/u_sw/g_in[3].u_skid/d0_reg[64]/C` -> `u_noc/u_sw/g_out[6].u_opc/owner_q_reg[1]/D` |
| v0.4 | AltSpreadLogic_high | 0.6 | 106.4 | 8 | 81.498 | 7416 | 4772 | `u_noc/u_sw/g_in[7].u_skid/d0_reg[64]/C` -> `u_noc/u_sw/g_out[2].u_opc/owner_q_reg[0]/D` |
