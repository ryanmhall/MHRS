`timescale 1ns / 1ps

// =============================================
// EC551 - MAX30102 + Butterworth + UART
//
// Live signal processing:
//
// MAX30102
//    |
//    | raw RED + IR
//    v
// Butterworth Filter (IR)
//    |
//    | filtered IR
//    v
// UART Transmitter
//    |
//    v
// Python Dashboard
//
// BPM is currently calculated by Python.
// =============================================

module max30102_filtered_top #(
    parameter integer CLK_HZ = 100000000,
    parameter integer I2C_TICK_CYCLES = 250
)(
    input wire clk,
    input wire reset,

    inout wire scl,
    inout wire sda,

    output wire [15:0] led,
    output wire uart_tx
);

    // =========================================
    // 1. RESET SYNCHRONIZATION
    // =========================================

    (* ASYNC_REG = "TRUE" *)
    reg [1:0] reset_sync = 2'b00;

    always @(posedge clk) begin
        reset_sync <= {
            reset_sync[0],
            reset
        };
    end

    wire rst = reset_sync[1];

    // =========================================
    // 2. RAW SENSOR SIGNALS
    // =========================================

    wire [15:0] sensor_led;

    wire [17:0] red;
    wire [17:0] ir;

    wire sample_valid;

    // =========================================
    // 3. EXISTING MAX30102 SENSOR INTERFACE
    // =========================================

    max30102_stream_sensor #(
        .CLK_HZ(CLK_HZ),
        .I2C_TICK_CYCLES(I2C_TICK_CYCLES)
    ) sensor (
        .clk(clk),
        .reset(reset),

        .scl(scl),
        .sda(sda),

        .led(sensor_led),

        .sample_valid(sample_valid),

        .red_out(red),
        .ir_out(ir)
    );

    // =========================================
    // 4. SAVE RAW RED AND IR VALUES
    // =========================================

    // The Butterworth filter needs several
    // clock cycles to finish processing.
    //
    // Store the corresponding raw measurements
    // until filtered_valid becomes HIGH.

    reg [17:0] red_latched = 18'd0;
    reg [17:0] ir_latched = 18'd0;

    always @(posedge clk) begin

        if (rst) begin

            red_latched <= 0;
            ir_latched <= 0;

        end else if (sample_valid) begin

            red_latched <= red;
            ir_latched <= ir;

        end
    end

    // =========================================
    // 5. BUTTERWORTH FILTER SIGNALS
    // =========================================

    wire signed [23:0] filtered_ir;

    wire filtered_valid;
    wire filter_busy;
    wire filter_overrun;

    // =========================================
    // 6. EXISTING VERILOG BUTTERWORTH FILTER
    // =========================================

    ppg_butterworth_bp ir_filter (
        .clk(clk),
        .rst(rst),

        .sample_valid(sample_valid),
        .raw_ppg(ir),

        .filtered_sample(filtered_ir),
        .filtered_valid(filtered_valid),

        .busy(filter_busy),
        .overrun(filter_overrun)
    );

    // =========================================
    // 7. BPM PLACEHOLDER
    // =========================================

    // Our Python dashboard currently
    // calculates BPM using autocorrelation.
    //
    // Once we build a verified Verilog
    // BPM module, these two signals can
    // be connected to that module instead.

    wire [7:0] bpm = 8'd0;
    wire bpm_valid = 1'b0;

    // =========================================
    // 8. NEW UART TRANSMITTER
    // =========================================

    wire uart_overrun;

    ppg_monitor_uart #(
        .CLK_HZ(CLK_HZ),
        .BAUD(115200)
    ) sender (
        .clk(clk),
        .rst(rst),

        // IMPORTANT:
        // Transmit only AFTER filtering
        // is complete.
        .sample_valid(filtered_valid),

        // Raw measurements saved earlier
        .red(red_latched),
        .ir(ir_latched),

        // Actual Verilog-filtered output
        .filtered_ir(filtered_ir),

        // Python currently calculates BPM
        .bpm(bpm),
        .bpm_valid(bpm_valid),

        .tx(uart_tx),
        .overrun(uart_overrun)
    );

    // =========================================
    // 9. FILTER OUTPUT LED INDICATORS
    // =========================================

    reg [6:0] filtered_count = 7'd0;
    reg filtered_sign = 1'b0;

    always @(posedge clk) begin

        if (rst) begin

            filtered_count <= 0;
            filtered_sign <= 0;

        end else if (filtered_valid) begin

            filtered_count <=
                filtered_count + 1'b1;

            filtered_sign <=
                filtered_ir[23];

        end
    end

    // =========================================
    // 10. FPGA LED OUTPUTS
    // =========================================

    // LED15 = sensor ready, no overrun
    // LED14 = sensor error or overrun
    // LED13 = filtered signal sign
    // LED12 = filtered sample activity
    // LED0-11 = raw sensor intensity bars

    assign led = {
        sensor_led[15] &&
            !filter_overrun &&
            !uart_overrun,

        sensor_led[14] ||
            filter_overrun ||
            uart_overrun,

        filtered_sign,

        filtered_count[6],

        sensor_led[11:0]
    };

endmodule