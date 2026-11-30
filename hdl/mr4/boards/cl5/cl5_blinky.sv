// =============================================================================
// FILE: hdl/mr4/boards/cl5/cl5_blinky.sv
// Colorlight 5A-75B rev 8.0 (LFE5U-25F-6BG256C) Minimal Programming Sanity Test
//
// Blinks the onboard green LED (J19 DATA_LED-, pin T6, active-low) at ~1.49 Hz
// directly from the 25 MHz board clock (pin P6). Does not drive or depend on
// R7 (KEY+ / UART RX) so the J19 USB-UART adapter can remain connected safely.
// =============================================================================

module cl5_blinky (
    input  wire clk_25mhz,
    output wire led_n
);
    reg [23:0] cnt = 24'd0;

    always @(posedge clk_25mhz) begin
        cnt <= cnt + 24'd1;
    end

    // Active-low onboard green LED on T6 (25 MHz / 2^24 ~= 1.49 Hz blink)
    assign led_n = ~cnt[23];
endmodule
