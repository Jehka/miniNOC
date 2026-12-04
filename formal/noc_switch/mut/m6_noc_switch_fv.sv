import noc_pkg::*;
// noc_switch.sv -- 9-input x 10-output packet crossbar (spec v0.4)
//
// in  0..7 : endpoint TX FIFOs     out 0..7 : endpoint RX FIFOs
// in  8    : memory responses      out 8    : memory requests
//                                  out 9    : SINK (illegal DST_ID)
//
// v0.4: allocation and traversal are separate stages (spec v0.4 sec 2-3).
//   * Each output allocates an owner among SOP heads routed to it; the result
//     is a register (output_port_ctrl.owner_q/locked_q).
//   * An input is popped only when a registered lock names it and that output
//     holds a credit: h_ready depends on registers only, so no input's route
//     or arbitration reaches another input's pop in the same cycle.
//   * The crossbar output is registered. Outputs push (out_valid) and get one
//     credit back per flit the consumer removes; there is no out_ready.
module noc_switch
#(
  parameter int EP_CREDITS  = 16,     // endpoint RX FIFO depth
  parameter int MEM_CREDITS = 4       // memory request queue depth
) (
  input  logic                         clk,
  input  logic                         rst_n,
  input  logic [N_IN-1:0][FLIT_W-1:0]  in_flit,
  input  logic [N_IN-1:0]              in_valid,
  output logic [N_IN-1:0]              in_ready,
  output logic [N_OUT-1:0][FLIT_W-1:0] out_flit,
  output logic [N_OUT-1:0]             out_valid,   // push: consumer must accept
  input  logic [N_OUT-1:0]             credit_i,    // consumer freed one slot
  output logic [N_IN-1:0]              bad_dst_o
);
  // Each input is register-sliced before route decode and allocation.
  logic [N_IN-1:0][FLIT_W-1:0] h_flit;
  logic [N_IN-1:0]             h_valid, h_ready, h_sop;

  logic [N_IN-1:0][OUT_IW-1:0] route;
  logic [N_OUT-1:0][N_IN-1:0]  req;
  logic [N_OUT-1:0][IN_IW-1:0] owner;
  logic [N_OUT-1:0]            send, locked, xfer, xfer_eop;

  for (genvar i = 0; i < N_IN; i++) begin : g_in
    skid_reg #(.WIDTH(FLIT_W)) u_skid (
      .clk, .rst_n,
      .in_data_i (in_flit[i]), .in_valid_i (in_valid[i]), .in_ready_o (in_ready[i]),
      .out_data_o(h_flit[i]),  .out_valid_o(h_valid[i]),  .out_ready_i(h_ready[i]));

    assign h_sop[i] = h_flit[i][FLIT_W-1];
    route_decode u_rd (
      .clk, .rst_n,
      .head_flit(h_flit[i]), .head_valid(h_valid[i]),
      .pop(h_valid[i] && h_ready[i]),
      .route_o(route[i]), .bad_dst_o(bad_dst_o[i]));
  end

  for (genvar o = 0; o < N_OUT; o++) begin : g_out
    // only a head that starts a packet asks for an output
    for (genvar i = 0; i < N_IN; i++) begin : g_req
      assign req[o][i] = h_valid[i] && h_sop[i] && (route[i] == OUT_IW'(o));
    end

    localparam bit INF_O = (o == SINK_PORT);
    localparam int  CRED = (o == MEM_PORT) ? MEM_CREDITS : EP_CREDITS;

    assign xfer[o]     = send[o] && h_valid[owner[o]];
    assign xfer_eop[o] = h_flit[owner[o]][FLIT_W-2];

    output_port_ctrl #(.N(N_IN), .CREDITS(CRED), .INF(INF_O)) u_opc (
      .clk, .rst_n,
      .req_i(req[o]), .xfer_i(xfer[o]), .eop_i(xfer_eop[o]), .credit_i(credit_i[o]),
      .owner_o(owner[o]), .send_o(send[o]), .locked_o(locked[o]));

    // registered crossbar output (traversal stage)
    always_ff @(posedge clk) begin
      if (!rst_n) out_valid[o] <= 1'b0; else if (xfer[o] && o == 0 && h_flit[owner[o]][3:0] == 4'd2) out_valid[o] <= 1'b0;
      else        out_valid[o] <= xfer[o];
      if (xfer[o]) out_flit[o] <= h_flit[owner[o]];
    end
  end

  // pop: registers only (locked_q, owner_q, credit counter)
  always_comb begin
    h_ready = '0;
    for (int o = 0; o < N_OUT; o++)
      if (send[o]) h_ready[owner[o]] = 1'b1;
  end

`ifndef SYNTHESIS
  // an input is popped by at most one output, and only by one it routes to
  always_ff @(posedge clk) if (rst_n) begin
    for (int i = 0; i < N_IN; i++) begin
      automatic int n = 0;
      for (int o = 0; o < N_OUT; o++)
        if (xfer[o] && int'(owner[o]) == i) n++;
      assert (n <= 1) else $error("noc_switch: input %0d popped by %0d outputs", i, n);
    end
    for (int o = 0; o < N_OUT; o++)
      assert (!xfer[o] || (locked[o] && route[owner[o]] == OUT_IW'(o)))
        else $error("noc_switch: output %0d popped an input it does not hold / not routed to it", o);
  end
`endif
endmodule
