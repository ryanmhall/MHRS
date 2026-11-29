`timescale 1ns / 1ps

// =============================================
// EC551 - FPGA PPG Monitor UART Transmitter
//
// UART: 115200 baud, 8N1
//
// Output packet:
// M,ssss,rrrrr,iiiii,ffffff,bb,v\n
//
// ssss   = sample sequence number
// rrrrr  = raw RED (18-bit)
// iiiii  = raw IR (18-bit)
// ffffff = filtered IR (signed 24-bit)
// bb     = BPM
// v      = BPM valid flag
//
// Numeric values are hexadecimal.
// =============================================

module ppg_monitor_uart #(
    parameter integer CLK_HZ = 100000000,
    parameter integer BAUD = 115200
)(
    input wire clk,
    input wire rst,

    input wire sample_valid,

    input wire [17:0] red,
    input wire [17:0] ir,

    input wire signed [23:0] filtered_ir,

    input wire [7:0] bpm,
    input wire bpm_valid,

    output wire tx,
    output reg overrun = 1'b0
);

    // =========================================
    // 1. UART TIMING
    // =========================================

    localparam integer BIT_CYCLES =
        (CLK_HZ + BAUD / 2) / BAUD;

    reg frame_busy = 1'b0;
    reg bit_busy = 1'b0;


    // =========================================
    // 2. SAVE INPUT DATA
    // =========================================

    reg [15:0] sequence_number = 0;
    reg [15:0] saved_sequence = 0;

    reg [19:0] saved_red = 0;
    reg [19:0] saved_ir = 0;

    reg [23:0] saved_filtered = 0;

    reg [7:0] saved_bpm = 0;
    reg saved_valid = 0;


    // =========================================
    // 3. TRANSMISSION REGISTERS
    // =========================================

    reg [5:0] byte_index = 0;
    reg [3:0] bit_index = 0;

    reg [9:0] shift = 10'h3FF;
    reg [31:0] baud_count = 0;

    reg [7:0] character;


    // =========================================
    // 4. HEX TO ASCII CONVERSION
    // =========================================

    function [7:0] hex_digit;

        input [3:0] digit;

        begin

            if (digit < 10)
                hex_digit = 8'h30 + digit;

            else
                hex_digit = 8'h41 + digit - 10;

        end

    endfunction


    // =========================================
    // 5. BUILD THE UART PACKET
    // =========================================

    always @* begin

        case (byte_index)

            // Header
            0: character = "M";
            1: character = ",";

            // Sequence number (4 hex digits)
            2: character =
                hex_digit(saved_sequence[15:12]);

            3: character =
                hex_digit(saved_sequence[11:8]);

            4: character =
                hex_digit(saved_sequence[7:4]);

            5: character =
                hex_digit(saved_sequence[3:0]);

            6: character = ",";

            // Raw RED (5 hex digits)
            7: character =
                hex_digit(saved_red[19:16]);

            8: character =
                hex_digit(saved_red[15:12]);

            9: character =
                hex_digit(saved_red[11:8]);

            10: character =
                hex_digit(saved_red[7:4]);

            11: character =
                hex_digit(saved_red[3:0]);

            12: character = ",";

            // Raw IR (5 hex digits)
            13: character =
                hex_digit(saved_ir[19:16]);

            14: character =
                hex_digit(saved_ir[15:12]);

            15: character =
                hex_digit(saved_ir[11:8]);

            16: character =
                hex_digit(saved_ir[7:4]);

            17: character =
                hex_digit(saved_ir[3:0]);

            18: character = ",";

            // Filtered IR (6 hex digits)
            19: character =
                hex_digit(saved_filtered[23:20]);

            20: character =
                hex_digit(saved_filtered[19:16]);

            21: character =
                hex_digit(saved_filtered[15:12]);

            22: character =
                hex_digit(saved_filtered[11:8]);

            23: character =
                hex_digit(saved_filtered[7:4]);

            24: character =
                hex_digit(saved_filtered[3:0]);

            25: character = ",";

            // BPM (2 hex digits)
            26: character =
                hex_digit(saved_bpm[7:4]);

            27: character =
                hex_digit(saved_bpm[3:0]);

            28: character = ",";

            // BPM valid flag
            29: character =
                saved_valid ? "1" : "0";

            // End of packet
            30: character = 8'h0A;

            default: character = 8'h0A;

        endcase

    end


    // =========================================
    // 6. UART OUTPUT
    // =========================================

    // UART idle state is HIGH.

    assign tx = bit_busy ? shift[0] : 1'b1;


    // =========================================
    // 7. MAIN UART STATE MACHINE
    // =========================================

    always @(posedge clk) begin

        if (rst) begin

            frame_busy <= 0;
            bit_busy <= 0;

            overrun <= 0;

            sequence_number <= 0;
            saved_sequence <= 0;

            saved_red <= 0;
            saved_ir <= 0;

            saved_filtered <= 0;

            saved_bpm <= 0;
            saved_valid <= 0;

            byte_index <= 0;
            bit_index <= 0;

            shift <= 10'h3FF;
            baud_count <= 0;

        end else begin

            // =================================
            // 8. RECEIVE FILTERED SAMPLE
            // =================================

            if (sample_valid) begin

                sequence_number <=
                    sequence_number + 1'b1;

                if (frame_busy) begin

                    // UART still transmitting.
                    overrun <= 1'b1;

                end else begin

                    // Save new sensor values.
                    saved_sequence <=
                        sequence_number;

                    saved_red <= {2'b00, red};

                    saved_ir <= {2'b00, ir};

                    saved_filtered <=
                        filtered_ir;

                    saved_bpm <= bpm;

                    saved_valid <= bpm_valid;

                    byte_index <= 0;

                    frame_busy <= 1'b1;

                end

            end


            // =================================
            // 9. TRANSMIT UART BITS
            // =================================

            if (bit_busy) begin

                if (baud_count == 0) begin

                    baud_count <= BIT_CYCLES - 1;

                    if (bit_index == 9) begin

                        bit_busy <= 1'b0;

                        // End of entire packet.
                        if (byte_index == 30) begin

                            frame_busy <= 1'b0;

                        end else begin

                            byte_index <=
                                byte_index + 1'b1;

                        end

                    end else begin

                        // Shift to next UART bit.
                        shift <= {
                            1'b1,
                            shift[9:1]
                        };

                        bit_index <=
                            bit_index + 1'b1;

                    end

                end else begin

                    baud_count <=
                        baud_count - 1'b1;

                end

            end else if (frame_busy) begin

                // Start a new UART character.
                //
                // 1 start bit: 0
                // 8 data bits: LSB first
                // 1 stop bit: 1

                shift <= {
                    1'b1,
                    character,
                    1'b0
                };

                bit_index <= 0;

                baud_count <= BIT_CYCLES - 1;

                bit_busy <= 1'b1;

            end

        end

    end

endmodule