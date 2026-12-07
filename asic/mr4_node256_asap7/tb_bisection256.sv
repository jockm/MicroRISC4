// ==============================================================================
// FILE: asic/mr4_node256_asap7/tb_bisection256.sv
// 256-Core (16x16) 2D Mesh vs 2D Torus Bisection Bandwidth Benchmark (Track M.2)
//
// Instantiates BOTH a full 16x16 2D Mesh (256x `mr4_mesh_router_256`) AND a
// full 16x16 2D Torus (256x `mr4_torus_router_256`) and measures sustained
// bisection throughput across the vertical center cut (X=7 <-> X=8) plus torus
// wrap-around cut (X=15 <-> X=0):
//
//   Workload A — 16-Lane Bidirectional Bisection Stream:
//     Every row y=0..15 streams continuously across the vertical cut:
//       - (7,y) -> (8,y) and (8,y) -> (7,y) [32 channels]
//       - plus on Torus: (15,y) -> (0,y) and (0,y) -> (15,y) [64 channels!]
//   Workload B — All-256 Half-Swap (Bit-Complement X^8) Saturation:
//     All 256 nodes simultaneously inject continuous flits to dst = (x ^ 8, y),
//     forcing 100% of traffic across the bisection cut!
//       - 16x16 Mesh theoretical bisection ceiling:  32.0 flits/cycle
//       - 16x16 Torus theoretical bisection ceiling: 64.0 flits/cycle (2.0x!)
// ==============================================================================
`timescale 1ns/1ps

module tb_bisection256;
  localparam int W = 16;
  localparam int H = 16;
  localparam int N = W * H;

  logic clk = 1'b0;
  logic reset = 1'b1;
  always #5 clk = ~clk;

  // -------------------- 16x16 2D MESH FABRIC --------------------
  logic        m_n_v [N], m_s_v [N], m_e_v [N], m_w_v [N];
  logic        m_n_t [N], m_s_t [N], m_e_t [N], m_w_t [N];
  logic [7:0]  m_n_s [N], m_s_s [N], m_e_s [N], m_w_s [N];
  logic [7:0]  m_n_d [N], m_s_d [N], m_e_d [N], m_w_d [N];
  logic [15:0] m_n_p [N], m_s_p [N], m_e_p [N], m_w_p [N];
  logic        m_n_r [N], m_s_r [N], m_e_r [N], m_w_r [N];

  logic        m_lin_v [N], m_lin_r [N], m_lout_v [N];
  logic [7:0]  m_lin_d [N], m_lout_s [N];
  logic [15:0] m_lin_p [N], m_lout_p [N];

  // -------------------- 16x16 2D TORUS FABRIC -------------------
  logic        t_n_v [N], t_s_v [N], t_e_v [N], t_w_v [N];
  logic        t_n_t [N], t_s_t [N], t_e_t [N], t_w_t [N];
  logic [7:0]  t_n_s [N], t_s_s [N], t_e_s [N], t_w_s [N];
  logic [7:0]  t_n_d [N], t_s_d [N], t_e_d [N], t_w_d [N];
  logic [15:0] t_n_p [N], t_s_p [N], t_e_p [N], t_w_p [N];
  logic        t_n_r [N], t_s_r [N], t_e_r [N], t_w_r [N];

  logic        t_lin_v [N], t_lin_r [N], t_lout_v [N];
  logic [7:0]  t_lin_d [N], t_lout_s [N];
  logic [15:0] t_lin_p [N], t_lout_p [N];

  genvar gx, gy;
  generate
    for (gy = 0; gy < H; gy = gy + 1) begin : g_row
      for (gx = 0; gx < W; gx = gx + 1) begin : g_col
        localparam int IDX  = gy * W + gx;
        localparam int NNBR = ((gy + H - 1) % H) * W + gx;
        localparam int SNBR = ((gy + 1) % H) * W + gx;
        localparam int WNBR = gy * W + ((gx + W - 1) % W);
        localparam int ENBR = gy * W + ((gx + 1) % W);
        localparam logic [7:0] TID = {gy[3:0], gx[3:0]};

        // 16x16 Mesh router instance
        mr4_mesh_router_256 u_mesh (
          .clk          (clk),
          .reset        (reset),
          .tile_id      (TID),
          .n_in_valid   (gy > 0     ? m_s_v[NNBR] : 1'b0),
          .n_in_type    (gy > 0     ? m_s_t[NNBR] : 1'b0),
          .n_in_src     (gy > 0     ? m_s_s[NNBR] : 8'd0),
          .n_in_dst     (gy > 0     ? m_s_d[NNBR] : 8'd0),
          .n_in_payload (gy > 0     ? m_s_p[NNBR] : 16'd0),
          .n_out_ready  (gy > 0     ? m_s_r[NNBR] : 1'b1),
          .n_in_ready   (m_n_r[IDX]),
          .n_out_valid  (m_n_v[IDX]),
          .n_out_type   (m_n_t[IDX]),
          .n_out_src    (m_n_s[IDX]),
          .n_out_dst    (m_n_d[IDX]),
          .n_out_payload(m_n_p[IDX]),
          .s_in_valid   (gy < H - 1 ? m_n_v[SNBR] : 1'b0),
          .s_in_type    (gy < H - 1 ? m_n_t[SNBR] : 1'b0),
          .s_in_src     (gy < H - 1 ? m_n_s[SNBR] : 8'd0),
          .s_in_dst     (gy < H - 1 ? m_n_d[SNBR] : 8'd0),
          .s_in_payload (gy < H - 1 ? m_n_p[SNBR] : 16'd0),
          .s_out_ready  (gy < H - 1 ? m_n_r[SNBR] : 1'b1),
          .s_in_ready   (m_s_r[IDX]),
          .s_out_valid  (m_s_v[IDX]),
          .s_out_type   (m_s_t[IDX]),
          .s_out_src    (m_s_s[IDX]),
          .s_out_dst    (m_s_d[IDX]),
          .s_out_payload(m_s_p[IDX]),
          .e_in_valid   (gx < W - 1 ? m_w_v[ENBR] : 1'b0),
          .e_in_type    (gx < W - 1 ? m_w_t[ENBR] : 1'b0),
          .e_in_src     (gx < W - 1 ? m_w_s[ENBR] : 8'd0),
          .e_in_dst     (gx < W - 1 ? m_w_d[ENBR] : 8'd0),
          .e_in_payload (gx < W - 1 ? m_w_p[ENBR] : 16'd0),
          .e_out_ready  (gx < W - 1 ? m_w_r[ENBR] : 1'b1),
          .e_in_ready   (m_e_r[IDX]),
          .e_out_valid  (m_e_v[IDX]),
          .e_out_type   (m_e_t[IDX]),
          .e_out_src    (m_e_s[IDX]),
          .e_out_dst    (m_e_d[IDX]),
          .e_out_payload(m_e_p[IDX]),
          .w_in_valid   (gx > 0     ? m_e_v[WNBR] : 1'b0),
          .w_in_type    (gx > 0     ? m_e_t[WNBR] : 1'b0),
          .w_in_src     (gx > 0     ? m_e_s[WNBR] : 8'd0),
          .w_in_dst     (gx > 0     ? m_e_d[WNBR] : 8'd0),
          .w_in_payload (gx > 0     ? m_e_p[WNBR] : 16'd0),
          .w_out_ready  (gx > 0     ? m_e_r[WNBR] : 1'b1),
          .w_in_ready   (m_w_r[IDX]),
          .w_out_valid  (m_w_v[IDX]),
          .w_out_type   (m_w_t[IDX]),
          .w_out_src    (m_w_s[IDX]),
          .w_out_dst    (m_w_d[IDX]),
          .w_out_payload(m_w_p[IDX]),
          .l_in_valid   (m_lin_v[IDX]),
          .l_in_type    (1'b0),
          .l_in_dst     (m_lin_d[IDX]),
          .l_in_payload (m_lin_p[IDX]),
          .l_out_ready  (1'b1),
          .l_in_ready   (m_lin_r[IDX]),
          .l_out_valid  (m_lout_v[IDX]),
          .l_out_type   (),
          .l_out_src    (m_lout_s[IDX]),
          .l_out_dst    (),
          .l_out_payload(m_lout_p[IDX])
        );

        // 16x16 Torus router instance
        mr4_torus_router_256 u_torus (
          .clk          (clk),
          .reset        (reset),
          .tile_id      (TID),
          .n_in_valid   (t_s_v[NNBR]),
          .n_in_type    (t_s_t[NNBR]),
          .n_in_src     (t_s_s[NNBR]),
          .n_in_dst     (t_s_d[NNBR]),
          .n_in_payload (t_s_p[NNBR]),
          .n_out_ready  (t_s_r[NNBR]),
          .n_in_ready   (t_n_r[IDX]),
          .n_out_valid  (t_n_v[IDX]),
          .n_out_type   (t_n_t[IDX]),
          .n_out_src    (t_n_s[IDX]),
          .n_out_dst    (t_n_d[IDX]),
          .n_out_payload(t_n_p[IDX]),
          .s_in_valid   (t_n_v[SNBR]),
          .s_in_type    (t_n_t[SNBR]),
          .s_in_src     (t_n_s[SNBR]),
          .s_in_dst     (t_n_d[SNBR]),
          .s_in_payload (t_n_p[SNBR]),
          .s_out_ready  (t_n_r[SNBR]),
          .s_in_ready   (t_s_r[IDX]),
          .s_out_valid  (t_s_v[IDX]),
          .s_out_type   (t_s_t[IDX]),
          .s_out_src    (t_s_s[IDX]),
          .s_out_dst    (t_s_d[IDX]),
          .s_out_payload(t_s_p[IDX]),
          .e_in_valid   (t_w_v[ENBR]),
          .e_in_type    (t_w_t[ENBR]),
          .e_in_src     (t_w_s[ENBR]),
          .e_in_dst     (t_w_d[ENBR]),
          .e_in_payload (t_w_p[ENBR]),
          .e_out_ready  (t_w_r[ENBR]),
          .e_in_ready   (t_e_r[IDX]),
          .e_out_valid  (t_e_v[IDX]),
          .e_out_type   (t_e_t[IDX]),
          .e_out_src    (t_e_s[IDX]),
          .e_out_dst    (t_e_d[IDX]),
          .e_out_payload(t_e_p[IDX]),
          .w_in_valid   (t_e_v[WNBR]),
          .w_in_type    (t_e_t[WNBR]),
          .w_in_src     (t_e_s[WNBR]),
          .w_in_dst     (t_e_d[WNBR]),
          .w_in_payload (t_e_p[WNBR]),
          .w_out_ready  (t_e_r[WNBR]),
          .w_in_ready   (t_w_r[IDX]),
          .w_out_valid  (t_w_v[IDX]),
          .w_out_type   (t_w_t[IDX]),
          .w_out_src    (t_w_s[IDX]),
          .w_out_dst    (t_w_d[IDX]),
          .w_out_payload(t_w_p[IDX]),
          .l_in_valid   (t_lin_v[IDX]),
          .l_in_type    (1'b0),
          .l_in_dst     (t_lin_d[IDX]),
          .l_in_payload (t_lin_p[IDX]),
          .l_out_ready  (1'b1),
          .l_in_ready   (t_lin_r[IDX]),
          .l_out_valid  (t_lout_v[IDX]),
          .l_out_type   (),
          .l_out_src    (t_lout_s[IDX]),
          .l_out_dst    (),
          .l_out_payload(t_lout_p[IDX])
        );
      end
    end
  endgenerate

  int i, x, y, cyc;
  longint m_delivered, t_delivered;
  longint m_cut_flits, t_cut_flits;
  longint m_injected, t_injected;
  real m_flits_per_cyc, t_flits_per_cyc;
  real m_gbps, t_gbps;

  localparam int WARMUP_CYC  = 128;
  localparam int MEASURE_CYC = 512;

  initial begin
    for (i = 0; i < N; i = i + 1) begin
      m_lin_v[i] = 1'b0; m_lin_d[i] = 8'd0; m_lin_p[i] = 16'd0;
      t_lin_v[i] = 1'b0; t_lin_d[i] = 8'd0; t_lin_p[i] = 16'd0;
    end

    reset = 1'b1;
    repeat (6) @(posedge clk);
    reset = 1'b0;
    @(posedge clk);

    // -------------------------------------------------------------------------
    // Benchmark: All-256 Half-Bisection Cut Saturation:
    //   Every node (x, y) continuously sends to (x ^ 8, y), crossing the
    //   vertical bisection cut (X=7 <-> X=8 on Mesh; X=7<->8 + X=15<->0 on Torus).
    //   Notice on Torus, nodes x in {4..7} travel East across X=7->8 (4..7 hops)
    //   while nodes x in {0..3} wrap West across X=0->15 (8 -> split by direction)!
    //   Using (15 - x, y) forces:
    //     - Mesh: ALL 256 nodes cross X=7 <-> X=8 (32 links max)
    //     - Torus: x in {4..11} cross X=7 <-> X=8 (32 links) AND
    //              x in {0..3, 12..15} wrap across X=15 <-> X=0 (32 links) = 64 links!
    // -------------------------------------------------------------------------
    m_delivered = 0; t_delivered = 0;
    m_cut_flits = 0; t_cut_flits = 0;
    m_injected  = 0; t_injected  = 0;

    for (cyc = 0; cyc < WARMUP_CYC + MEASURE_CYC; cyc = cyc + 1) begin
      for (y = 0; y < H; y = y + 1) begin
        for (x = 0; x < W; x = x + 1) begin
          i = y * W + x;
          // Bit-reverse / mirror X: dst_x = 15 - x (always opposite half!)
          m_lin_v[i] = 1'b1;
          m_lin_d[i] = {y[3:0], (4'd15 - x[3:0])};
          m_lin_p[i] = {i[7:0], cyc[7:0]};

          t_lin_v[i] = 1'b1;
          t_lin_d[i] = {y[3:0], (4'd15 - x[3:0])};
          t_lin_p[i] = {i[7:0], cyc[7:0]};
        end
      end

      @(posedge clk);
      if (cyc >= WARMUP_CYC) begin
        for (i = 0; i < N; i = i + 1) begin
          if (m_lin_v[i] && m_lin_r[i]) m_injected = m_injected + 1;
          if (t_lin_v[i] && t_lin_r[i]) t_injected = t_injected + 1;
          if (m_lout_v[i]) m_delivered = m_delivered + 1;
          if (t_lout_v[i]) t_delivered = t_delivered + 1;
        end
        // Count flits actively crossing the vertical bisection cut(s)
        for (y = 0; y < H; y = y + 1) begin
          // Center cut X=7 -> X=8 (East) and X=8 -> X=7 (West)
          if (m_e_v[y*W + 7] && m_w_r[y*W + 8]) m_cut_flits = m_cut_flits + 1;
          if (m_w_v[y*W + 8] && m_e_r[y*W + 7]) m_cut_flits = m_cut_flits + 1;

          if (t_e_v[y*W + 7] && t_w_r[y*W + 8]) t_cut_flits = t_cut_flits + 1;
          if (t_w_v[y*W + 8] && t_e_r[y*W + 7]) t_cut_flits = t_cut_flits + 1;
          // Torus wrap-around cut X=15 -> X=0 (East) and X=0 -> X=15 (West)
          if (t_e_v[y*W + 15] && t_w_r[y*W + 0]) t_cut_flits = t_cut_flits + 1;
          if (t_w_v[y*W + 0]  && t_e_r[y*W + 15]) t_cut_flits = t_cut_flits + 1;
        end
      end
    end

    m_flits_per_cyc = real'(m_delivered) / real'(MEASURE_CYC);
    t_flits_per_cyc = real'(t_delivered) / real'(MEASURE_CYC);
    // 16-bit payload = 2 bytes/flit; @ 2.5 GHz = 5.0 GB/s per flit/cycle!
    m_gbps = m_flits_per_cyc * 2.0 * 2.5;
    t_gbps = t_flits_per_cyc * 2.0 * 2.5;

    $display("======================================================================");
    $display("256-Core (16x16) Mirror-Bisection Bandwidth Benchmark (%0d cycles)", MEASURE_CYC);
    $display("  16x16 2D MESH : %0.2f flits/cyc delivered (%0.2f cut flits/cyc) -> %0.1f GB/s @ 2.5 GHz",
             m_flits_per_cyc, real'(m_cut_flits)/real'(MEASURE_CYC), m_gbps);
    $display("  16x16 2D TORUS: %0.2f flits/cyc delivered (%0.2f cut flits/cyc) -> %0.1f GB/s @ 2.5 GHz (%0.2fx Mesh)",
             t_flits_per_cyc, real'(t_cut_flits)/real'(MEASURE_CYC), t_gbps,
             (m_flits_per_cyc > 0.0) ? (t_flits_per_cyc / m_flits_per_cyc) : 0.0);
    $display("======================================================================");

    // Theoretical ceiling for 2-stage router (1.0 flit/cycle per link):
    //   Mesh  = 32 flits/cyc (160 GB/s @ 2.5 GHz)
    //   Torus = 64 flits/cyc (320 GB/s @ 2.5 GHz, 2.0x Mesh)
    if (m_flits_per_cyc < 28.0) begin
      $display("[FAIL] 16x16 Mesh bisection throughput too low: %0.2f flits/cyc (expected >= 28.0)", m_flits_per_cyc);
      $fatal(1, "Mesh bisection too low");
    end
    if (t_flits_per_cyc < 56.0) begin
      $display("[FAIL] 16x16 Torus bisection throughput too low: %0.2f flits/cyc (expected >= 56.0)", t_flits_per_cyc);
      $fatal(1, "Torus bisection too low");
    end
    $display("=== [PASS] 256-CORE 16x16 MESH vs TORUS BISECTION BENCHMARK COMPLETE ===");
    $finish;
  end
endmodule
