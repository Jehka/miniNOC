import noc_pkg::*;
// fv_noc_switch.sv -- formal harness for the full miniNOC noc_switch (9 in x 10 out).
//
// Every flit is tagged by the environment: data[11:8] = source input, data[3:0] =
// that input's flit sequence number (mod 16). DST (data[15:12] in the narrowed
// formal package) is free. The switch is data-independent apart from sop, eop and
// DST, so proving it on 16-bit data covers the 64-bit design.
//
// Environment (assumptions):
//   E1  ready/valid: an offered flit that is not accepted stays offered, unchanged
//   E2  framing: an input's first flit, and the first after an eop, has sop=1;
//       flits inside a packet have sop=0
//   E3  tags as above
//   E4  (LIVE only) sinks always ready, sources never stall inside a packet, and
//       packets are at most PKT_MAX flits long
//
// Properties:
//   S1  output stability: a stalled output flit stays offered, unchanged
//   S2  no interleaving: inside a packet, an output carries one source only, and
//       framing is preserved (sop only between packets)
//   S3  routing: a packet leaves on the output its DST_ID selects (9..15 -> SINK)
//   S4  integrity: each input's flits leave in order, none dropped or duplicated
//   S5  an input's flit leaves on at most one output per cycle
//   S6  (LIVE only -- WORK IN PROGRESS, NOT YET PROVEN) bounded wait: an offered
//       input flit is accepted within WAIT_MAX cycles
//   L1  whenever an output has a selected input, that input routes to it (proven;
//       makes the route compare in noc_switch h_ready redundant, see README)
module fv_noc_switch(input wire clk);
  localparam int PKT_MAX  = 3;
`ifndef WAIT_MAX
  `define WAIT_MAX 40
`endif
  localparam int WAIT_MAX = `WAIT_MAX;

  reg rst_n = 1'b0;
  always @(posedge clk) rst_n <= 1'b1;

  (* anyseq *) wire [N_IN-1:0][FLIT_W-1:0] in_flit;
  (* anyseq *) wire [N_IN-1:0]             in_valid;
  (* anyseq *) wire [N_OUT-1:0]            out_ready;
  wire [N_IN-1:0]              in_ready;
  wire [N_OUT-1:0][FLIT_W-1:0] out_flit;
  wire [N_OUT-1:0]             out_valid;
  wire [N_IN-1:0]              bad_dst;

  noc_switch dut (.clk(clk), .rst_n(rst_n),
    .in_flit(in_flit), .in_valid(in_valid), .in_ready(in_ready),
    .out_flit(out_flit), .out_valid(out_valid), .out_ready(out_ready),
    .bad_dst_o(bad_dst));

  function automatic [3:0] f_src(input [FLIT_W-1:0] f); f_src = f[11:8]; endfunction
  function automatic [3:0] f_seq(input [FLIT_W-1:0] f); f_seq = f[3:0];  endfunction
  function automatic       f_sop(input [FLIT_W-1:0] f); f_sop = f[FLIT_W-1]; endfunction
  function automatic       f_eop(input [FLIT_W-1:0] f); f_eop = f[FLIT_W-2]; endfunction
  function automatic [3:0] f_dst(input [FLIT_W-1:0] f); f_dst = f[H_DST_HI:H_DST_LO]; endfunction

  // ---------------- environment ----------------
  reg [N_IN-1:0]             in_open;          // input is inside a packet
  reg [N_IN-1:0][3:0]        in_seq;           // next sequence number per input
  reg [N_IN-1:0][1:0]        in_len;           // flits of the open packet so far
  reg [N_IN-1:0]             stall_q;
  reg [N_IN-1:0][FLIT_W-1:0] stall_flit_q;

  genvar gi;
  generate for (gi = 0; gi < N_IN; gi++) begin : env
    wire acc = in_valid[gi] && in_ready[gi];
    always @(posedge clk) begin
      if (!rst_n) begin
        in_open[gi] <= 1'b0; in_seq[gi] <= 4'd0; in_len[gi] <= 2'd0; stall_q[gi] <= 1'b0;
      end else begin
        stall_q[gi]      <= in_valid[gi] && !in_ready[gi];
        stall_flit_q[gi] <= in_flit[gi];
        if (acc) begin
          in_seq[gi]  <= in_seq[gi] + 1'b1;
          in_open[gi] <= !f_eop(in_flit[gi]);
          in_len[gi]  <= f_eop(in_flit[gi]) ? 2'd0 : in_len[gi] + 1'b1;
        end
      end
    end
    always @* if (rst_n) begin
      if (stall_q[gi]) assume (in_valid[gi] && in_flit[gi] == stall_flit_q[gi]);  // E1
      if (in_valid[gi]) begin
        assume (f_sop(in_flit[gi]) == !in_open[gi]);                              // E2
        assume (f_src(in_flit[gi]) == gi && f_seq(in_flit[gi]) == in_seq[gi]);    // E3
      end
`ifdef LIVE
      if (in_open[gi]) assume (in_valid[gi]);                                     // E4
      if (in_valid[gi] && in_len[gi] == PKT_MAX-1) assume (f_eop(in_flit[gi]));
`endif
    end
  end endgenerate
`ifdef LIVE
  always @* assume (&out_ready);                                                  // E4
`endif

  // ---------------- output-side checks ----------------
  reg [N_OUT-1:0]             out_open;
  reg [N_OUT-1:0][3:0]        out_src;
  reg [N_IN-1:0][3:0]         out_seq;         // next expected sequence per input
  reg [N_OUT-1:0]             ostall_q;
  reg [N_OUT-1:0][FLIT_W-1:0] ostall_flit_q;

  genvar go;
  generate for (go = 0; go < N_OUT; go++) begin : chk
    wire xfer = out_valid[go] && out_ready[go];
    wire [FLIT_W-1:0] f = out_flit[go];
    wire [3:0] dsel = (f_dst(f) <= MEM_PORT) ? f_dst(f) : SINK_PORT;
    always @(posedge clk) begin
      if (!rst_n) begin
        out_open[go] <= 1'b0; ostall_q[go] <= 1'b0;
      end else begin
        ostall_q[go]      <= out_valid[go] && !out_ready[go];
        ostall_flit_q[go] <= f;
        if (xfer) begin
          out_open[go] <= !f_eop(f);
          if (f_sop(f)) out_src[go] <= f_src(f);
        end
      end
    end
    always @* if (rst_n) begin
      if (ostall_q[go]) assert (out_valid[go] && f == ostall_flit_q[go]);         // S1
      if (out_valid[go]) begin
        assert (f_sop(f) == !out_open[go]);                                       // S2 framing
        if (out_open[go]) assert (f_src(f) == out_src[go]);                       // S2 no interleave
        if (f_sop(f)) assert (dsel == go);                                        // S3
        assert (f_src(f) < N_IN && f_seq(f) == out_seq[f_src(f)]);                // S4 order
      end
    end
  end endgenerate

  // S4/S5: per input, count transfers this cycle and advance the expected sequence
  generate for (gi = 0; gi < N_IN; gi++) begin : seqchk
    wire [N_OUT-1:0] hit;
    genvar o2;
    for (o2 = 0; o2 < N_OUT; o2++) begin : h
      assign hit[o2] = out_valid[o2] && out_ready[o2] && f_src(out_flit[o2]) == gi;
    end
    always @* if (rst_n) assert ((hit & (hit - 1'b1)) == '0);                    // S5
    always @(posedge clk) begin
      if (!rst_n)    out_seq[gi] <= 4'd0;
      else if (|hit) out_seq[gi] <= out_seq[gi] + 1'b1;
    end
    // S4 no loss: nothing is in flight that the outputs have not yet delivered,
    // beyond what the 2-entry input slice can hold
    always @* if (rst_n) assert (4'(in_seq[gi] - out_seq[gi]) <= 4'd2);
`ifdef LIVE
    reg [5:0] wait_cnt;
    always @(posedge clk)
      if (!rst_n || !(in_valid[gi] && !in_ready[gi])) wait_cnt <= 0;
      else if (wait_cnt != 6'h3f)                     wait_cnt <= wait_cnt + 1'b1;
    always @* if (rst_n) assert (wait_cnt <= WAIT_MAX);                           // S6
`endif
  end endgenerate
`ifdef COVER
  // Non-vacuity: real traffic is possible under the environment assumptions.
  wire [N_OUT-1:0] c_x;
  generate for (go = 0; go < N_OUT; go++) begin : cx
    assign c_x[go] = out_valid[go] && out_ready[go];
  end endgenerate
  always @* if (rst_n) begin
    cover (out_seq[0] == 4'd3);                                   // 3 flits from input 0 delivered
    cover ((c_x & (c_x - 1'b1)) != '0);                           // two outputs move in the same cycle
    cover (c_x[SINK_PORT] && f_eop(out_flit[SINK_PORT]));         // a packet completes into SINK
    cover (out_open[0] && !out_ready[0] && out_valid[0] && out_seq[1] == 4'd2);  // mid-packet stall
  end
`endif

`ifndef NO_HELPER
  // ---------------- inductive strengthening (not claims) ----------------
  // Probes tied to internal switch state by the build script (connect after flatten).
  (* keep *) wire [N_IN-1:0]              p_hv, p_v1, p_open;
  (* keep *) wire [N_IN-1:0][FLIT_W-1:0]  p_h, p_d1;
  (* keep *) wire [N_IN-1:0][OUT_IW-1:0]  p_route;
  (* keep *) wire [N_OUT-1:0]             p_lk;
  (* keep *) wire [N_OUT-1:0][IN_IW-1:0]  p_own;
  (* keep *) wire [N_OUT-1:0]             p_have;

  generate for (gi = 0; gi < N_IN; gi++) begin : inv_in
    wire [3:0] cnt = p_hv[gi] + p_v1[gi];
    always @* if (rst_n) begin
      assert (!p_v1[gi] || p_hv[gi]);                                             // J1
      assert (4'(in_seq[gi] - out_seq[gi]) == cnt);                               // J2
      if (p_hv[gi]) assert (f_src(p_h[gi]) == gi && f_seq(p_h[gi]) == out_seq[gi]);           // J3
      if (p_v1[gi]) assert (f_src(p_d1[gi]) == gi && f_seq(p_d1[gi]) == 4'(out_seq[gi] + 1));
      if (p_hv[gi]) assert (f_sop(p_h[gi]) == !p_open[gi]);                       // J4
      if (p_v1[gi]) assert (f_sop(p_d1[gi]) == f_eop(p_h[gi]));
      assert (in_open[gi] == (p_v1[gi] ? !f_eop(p_d1[gi]) :                       // J5
                              p_hv[gi] ? !f_eop(p_h[gi]) : p_open[gi]));
      if (p_open[gi]) assert (p_route[gi] < N_OUT && out_open[p_route[gi]] &&     // J6
                              out_src[p_route[gi]] == gi);
    end
  end endgenerate

  generate for (go = 0; go < N_OUT; go++) begin : inv_out
    always @* if (rst_n) begin
      if (p_lk[go]) assert (p_own[go] < N_IN);                                    // K3
      if (out_open[go]) assert (p_lk[go] && p_own[go] == out_src[go] &&           // K1
                                out_src[go] < N_IN && p_open[out_src[go]] &&
                                p_route[out_src[go]] == go);
      // L1 (a claim, proven with the rest): whenever output o has a selected input,
      // that input routes to o. So the route compare in noc_switch's h_ready loop
      // is redundant -- and it sits on the arbitration critical path.
      if (p_have[go]) assert (p_own[go] < N_IN && p_route[p_own[go]] == go);     // L1
      if (p_lk[go] && !out_open[go]) assert (p_own[go] < N_IN && p_hv[p_own[go]] &&   // K2
                                f_sop(p_h[p_own[go]]) && !p_open[p_own[go]] &&
                                p_route[p_own[go]] == go);
    end
  end endgenerate
`endif
endmodule
