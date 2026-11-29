`timescale 1ns / 1ps

// =============================================
// EC551 - Full Recording Verilog Testbench
//
// Reads:
//   selected_red.mem
//   selected_ir.mem
//   selected_count.txt
//
// Processing:
//   Recorded RED + IR
//       -> Verilog Butterworth filter
//       -> Verilog UART transmitter
//       -> UART receiver (testbench)
//       -> uart_monitor_frames.txt
//
// Automatically handles all four recordings.
//
// The UART is accelerated for simulation.
// Physical FPGA UART remains 115200 baud.
// =============================================

module tb_ppg_filter_uart;

    // =========================================
    // 1. SETTINGS
    // =========================================

    localparam integer MAX_SAMPLES = 20000;

    // Simulated FPGA clock: 100 MHz
    reg clk = 0;

    always #5 clk = ~clk;

    reg rst = 1;

    reg sample_valid = 0;

    reg [17:0] raw_red = 0;
    reg [17:0] raw_ir = 0;


    // =========================================
    // 2. MEMORY FILES
    // =========================================

    // These paths point to the files generated
    // by prepare_ppg_input.py.

    reg [17:0] red_samples [0:MAX_SAMPLES-1];
    reg [17:0] ir_samples  [0:MAX_SAMPLES-1];

    integer sample_count = 0;

    integer count_file;
    integer read_result;

    integer i;


    // =========================================
    // 3. BUTTERWORTH FILTER
    // =========================================

    wire signed [23:0] filtered_ir;

    wire filtered_valid;
    wire filter_busy;
    wire filter_overrun;

    ppg_butterworth_bp ir_filter (
        .clk(clk),
        .rst(rst),

        .sample_valid(sample_valid),
        .raw_ppg(raw_ir),

        .filtered_sample(filtered_ir),
        .filtered_valid(filtered_valid),

        .busy(filter_busy),
        .overrun(filter_overrun)
    );


    // =========================================
    // 4. SAVE MATCHING RAW MEASUREMENTS
    // =========================================

    reg [17:0] red_latched = 0;
    reg [17:0] ir_latched = 0;

    always @(posedge clk) begin

        if (rst) begin

            red_latched <= 0;
            ir_latched <= 0;

        end else if (sample_valid) begin

            red_latched <= raw_red;
            ir_latched <= raw_ir;

        end

    end


    // =========================================
    // 5. VERILOG UART TRANSMITTER
    // =========================================

    wire uart_tx;
    wire uart_overrun;

    // Accelerated UART for simulation.
    // 50 MHz baud = 2 FPGA clock cycles/bit.
    //
    // The physical FPGA top module still
    // uses the real UART rate of 115200.

    ppg_monitor_uart #(
        .CLK_HZ(100000000),
        .BAUD(50000000)
    ) sender (
        .clk(clk),
        .rst(rst),

        .sample_valid(filtered_valid),

        .red(red_latched),
        .ir(ir_latched),

        .filtered_ir(filtered_ir),

        // BPM is currently calculated by Python
        .bpm(8'd0),
        .bpm_valid(1'b0),

        .tx(uart_tx),
        .overrun(uart_overrun)
    );


    // =========================================
    // 6. UART RECEIVER
    // =========================================

    // Decode transmitted serial bits and
    // reconstruct the original ASCII packets.

    integer output_file;

    integer frame_count = 0;
    integer byte_count = 0;

    integer bit_number;

    reg [7:0] received_byte;


    always @(negedge uart_tx) begin

        if (!rst) begin

            // Start bit center.
            #11;

            if (uart_tx !== 1'b0) begin

                $fatal(
                    1,
                    "UART start bit error"
                );

            end

            // Receive 8 data bits.
            // UART sends least-significant bit first.

            for (
                bit_number = 0;
                bit_number < 8;
                bit_number = bit_number + 1
            ) begin

                #20;

                received_byte[bit_number] =
                    uart_tx;

            end

            // Check stop bit.
            #20;

            if (uart_tx !== 1'b1) begin

                $fatal(
                    1,
                    "UART stop bit error"
                );

            end

            // Save decoded character.
            $fwrite(
                output_file,
                "%c",
                received_byte
            );

            byte_count = byte_count + 1;

            // Newline means packet completed.
            if (received_byte == 8'h0A) begin

                frame_count = frame_count + 1;

                // Make complete packets immediately
                // available to Python.
                $fflush(output_file);

            end

        end

    end


    // =========================================
    // 7. TEST PROCEDURE
    // =========================================

    initial begin

        $display(
            "===================================="
        );

        $display(
            "EC551 FULL PPG VERILOG SIMULATION"
        );

        $display(
            "===================================="
        );


        // =====================================
        // 8. READ SELECTED SAMPLE COUNT
        // =====================================

        count_file = $fopen(
            "C:/Users/austi/EC601FinalProj/"
            // Paths are joined below.
            ,
            "r"
        );

        // The temporary handle above is replaced
        // immediately with the full file path.
        if (count_file != 0)
            $fclose(count_file);

        count_file = $fopen(
            "C:/Users/austi/EC601FinalProj/ppg_demo_input/selected_count.txt",
            "r"
        );

        if (count_file == 0) begin

            $fatal(
                1,
                "Cannot open selected_count.txt"
            );

        end

        read_result = $fscanf(
            count_file,
            "%d",
            sample_count
        );

        $fclose(count_file);

        if (read_result != 1) begin

            $fatal(
                1,
                "Could not read sample count"
            );

        end

        if (
            sample_count <= 0 ||
            sample_count > MAX_SAMPLES
        ) begin

            $fatal(
                1,
                "Invalid sample count: %0d",
                sample_count
            );

        end


        // =====================================
        // 9. LOAD RED AND IR RECORDINGS
        // =====================================

        $readmemh(
            "C:/Users/austi/EC601FinalProj/ppg_demo_input/selected_red.mem",
            red_samples,
            0,
            sample_count - 1
        );

        $readmemh(
            "C:/Users/austi/EC601FinalProj/ppg_demo_input/selected_ir.mem",
            ir_samples,
            0,
            sample_count - 1
        );


        $display(
            "Loaded %0d RED + IR samples",
            sample_count
        );

        $display(
            "Recording duration: %0d seconds approximately",
            sample_count / 100
        );


        // =====================================
        // 10. OPEN UART OUTPUT FILE
        // =====================================

        output_file = $fopen(
            "uart_monitor_frames.txt",
            "w"
        );

        if (output_file == 0) begin

            $fatal(
                1,
                "Cannot create UART output file"
            );

        end


        // =====================================
        // 11. RESET HARDWARE
        // =====================================

        repeat (6) @(negedge clk);

        rst = 0;


        // =====================================
        // 12. SEND ALL RECORDED SAMPLES
        // =====================================

        for (
            i = 0;
            i < sample_count;
            i = i + 1
        ) begin

            @(negedge clk);

            // Use actual RED and IR separately.
            raw_red = red_samples[i];
            raw_ir = ir_samples[i];

            // Tell Butterworth a new sample
            // has arrived.
            sample_valid = 1'b1;

            @(negedge clk);

            sample_valid = 1'b0;

            // Wait for filter and accelerated
            // UART transmission to complete.
            repeat (700) @(negedge clk);

            // Progress update every 1000 samples.
            if (
                (i + 1) % 1000 == 0
            ) begin

                $display(
                    "Processed %0d / %0d samples",
                    i + 1,
                    sample_count
                );

            end

        end


        // =====================================
        // 13. FINISH LAST UART PACKET
        // =====================================

        repeat (1500) @(negedge clk);


        // =====================================
        // 14. CHECK RESULTS
        // =====================================

        $display(
            "===================================="
        );

        $display(
            "Samples sent: %0d",
            sample_count
        );

        $display(
            "UART frames received: %0d",
            frame_count
        );

        $display(
            "UART bytes received: %0d",
            byte_count
        );


        if (filter_overrun) begin

            $fatal(
                1,
                "FAIL: Butterworth filter overrun"
            );

        end


        if (uart_overrun) begin

            $fatal(
                1,
                "FAIL: UART overrun"
            );

        end


        if (frame_count != sample_count) begin

            $fatal(
                1,
                "FAIL: Expected %0d frames, received %0d",
                sample_count,
                frame_count
            );

        end


        if (byte_count != sample_count * 31) begin

            $fatal(
                1,
                "FAIL: Incorrect number of UART bytes"
            );

        end


        $fclose(output_file);

        $display(
            "===================================="
        );

        $display(
            "PASS: ALL UART FRAMES RECEIVED"
        );

        $display(
            "Output: uart_monitor_frames.txt"
        );

        $display(
            "===================================="
        );

        $finish;

    end

endmodule