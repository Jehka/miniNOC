// fv_rr_arbiter.sv -- formal harness for miniNOC rr_arbiter (N = 9).
//
// Environment (assumptions) model how output_port_ctrl drives the arbiter:
//   A1  release only of the input that currently holds the grant
//   A2  a granted requester keeps requesting until it is released (packet lock)
//
// Properties:
//   P1  grant is one-hot or zero
//   P2  no grant without a request
//   P3  work-conserving: any request => some grant
//   P4  bounded fairness: while input W waits, at most N-1 other packets are
//       released before W is granted (W is an arbitrary, fixed input)
module fv_rr_arbiter(input wire clk);
  localparam int N  = 9;
  localparam int IW = $clog2(N);

  reg rst_n = 1'b0;
  always @(posedge clk) rst_n <= 1'b1;

  (* anyseq *) wire [N-1:0]  req;
  (* anyseq *) wire          release_i;
  (* anyseq *) wire [IW-1:0] release_idx;

  wire [N-1:0]  gnt;
  wire [IW-1:0] gnt_idx;
  wire          gnt_valid;

  rr_arbiter #(.N(N)) dut (
    .clk(clk), .rst_n(rst_n), .req_i(req),
    .release_i(release_i), .release_idx_i(release_idx),
    .gnt_o(gnt), .gnt_idx_o(gnt_idx), .gnt_valid_o(gnt_valid)
  );

  // ---------------- environment ----------------
  always @* if (rst_n) begin
    // A1
    if (release_i) assume (gnt_valid && release_idx == gnt_idx);
  end

  reg          held;          // a grant is outstanding (not yet released)
  reg [IW-1:0] held_idx;
  always @(posedge clk) begin
    if (!rst_n)                      held <= 1'b0;
    else if (release_i)              held <= 1'b0;
    else if (gnt_valid && !held)   begin held <= 1'b1; held_idx <= gnt_idx; end
  end
  // A2: the holder keeps its request up until released
  always @* if (rst_n && held) assume (req[held_idx]);

  // ---------------- properties ----------------
  always @* if (rst_n) begin
    assert ((gnt & (gnt - 1'b1)) == '0);       // P1
    assert (!gnt_valid || req[gnt_idx]);       // P2
    assert (!(|req) || gnt_valid);             // P3
    assert (!gnt_valid || gnt == (1 << gnt_idx));
  end

  // P4: watched input W, counter of other releases while W waits
  (* anyconst *) wire [IW-1:0] W;
  always @* assume (W < N);

  reg [IW:0] others;
  always @(posedge clk) begin
    if (!rst_n || !req[W] || (release_i && release_idx == W))
      others <= '0;
    else if (release_i)
      others <= others + 1'b1;
  end
  always @* if (rst_n) assert (others <= N-1);

  // Inductive strengthening: each release ahead of W moves the pointer
  // strictly closer to W (cyclically), so  others + dist(ptr, W) <= N-1.
  // ptr is tied to dut.rr_ptr by the yosys script (connect after flatten),
  // so the RTL needs no debug port.
  (* keep *) wire [IW-1:0] ptr;
  wire [IW:0]   dist = (W >= ptr) ? (W - ptr) : (W + N - ptr);
`ifndef NO_HELPER
  always @* if (rst_n) begin
    assert (ptr < N);
    if (req[W]) assert (others + dist <= N-1);
  end
`endif
endmodule
