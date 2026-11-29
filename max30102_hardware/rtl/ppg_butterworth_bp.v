
`timescale 1ns / 1ps

module ppg_butterworth_bp (
    input wire clk,
    input wire rst,

    input wire sample_valid,
    input wire [17:0] raw_ppg,

    output reg signed [23:0] filtered_sample,
    output reg filtered_valid,

    output wire busy,
    output reg overrun
);

    // ---------------------------------------
    // 1. State machine
    // ---------------------------------------

    localparam IDLE   = 2'd0;
    localparam MAC    = 2'd1;
    localparam COMMIT = 2'd2;

    reg [1:0] state;
    reg [1:0] section;
    reg [2:0] tap;

    // ---------------------------------------
    // 2. Remove initial DC baseline
    // ---------------------------------------

    reg [17:0] initial_baseline;
    reg baseline_valid;

    wire signed [19:0] centered_sample;

    assign centered_sample = baseline_valid
        ? ($signed({2'b00, raw_ppg})
           - $signed({2'b00, initial_baseline}))
        : 20'sd0;

    // ---------------------------------------
    // 3. Store previous samples
    // ---------------------------------------

    // Four second-order filter sections.
    // Each section remembers:
    // x[n-1], x[n-2], y[n-1], y[n-2]

    reg signed [39:0] x1 [0:3];
    reg signed [39:0] x2 [0:3];
    reg signed [39:0] y1 [0:3];
    reg signed [39:0] y2 [0:3];

    reg signed [39:0] section_in;

    // ---------------------------------------
    // 4. Butterworth coefficients
    // ---------------------------------------

    // Bandpass: 0.5 to 4 Hz
    // Sample rate: 100 Hz
    //
    // SciPy design:
    // butter(4, [0.5, 4], btype="bandpass",
    //        fs=100, output="sos")
    //
    // Coefficients use signed Q28 integers.
    // Feedback coefficient signs are included.

    function signed [31:0] coefficient;
        input [1:0] s;
        input [2:0] t;

        begin
            coefficient = 0;

            case ({s, t})

                // Section 0
                5'd0: coefficient = 32'sd29899;
                5'd1: coefficient = 32'sd59797;
                5'd2: coefficient = 32'sd29899;
                5'd3: coefficient = 32'sd450084510;
                5'd4: coefficient = -32'sd190804435;

                // Section 1
                5'd8:  coefficient = 32'sd268435456;
                5'd9:  coefficient = 32'sd536870912;
                5'd10: coefficient = 32'sd268435456;
                5'd11: coefficient = 32'sd484998192;
                5'd12: coefficient = -32'sd231549662;

                // Section 2
                5'd16: coefficient = 32'sd268435456;
                5'd17: coefficient = -32'sd536870912;
                5'd18: coefficient = 32'sd268435456;
                5'd19: coefficient = 32'sd518991272;
                5'd20: coefficient = -32'sd250962000;

                // Section 3
                5'd24: coefficient = 32'sd268435456;
                5'd25: coefficient = -32'sd536870912;
                5'd26: coefficient = 32'sd268435456;
                5'd27: coefficient = 32'sd531403280;
                5'd28: coefficient = -32'sd263242996;

                default: coefficient = 0;

            endcase
        end
    endfunction

    // ---------------------------------------
    // 5. Select multiplication terms
    // ---------------------------------------

    reg signed [39:0] term_value;
    reg signed [31:0] term_coefficient;

    always @(*) begin

        term_coefficient = coefficient(section, tap);

        case (tap)
            3'd0: term_value = section_in;
            3'd1: term_value = x1[section];
            3'd2: term_value = x2[section];
            3'd3: term_value = y1[section];
            3'd4: term_value = y2[section];
            default: term_value = 0;
        endcase

    end

    // ---------------------------------------
    // 6. Fixed-point arithmetic
    // ---------------------------------------

    // One 40-bit x 32-bit signed multiply.
    wire signed [71:0] product;

    assign product = term_value * term_coefficient;

    // Sign-extend product before accumulation.
    wire signed [75:0] product_extended;

    assign product_extended = {
        {4{product[71]}}, product
    };

    reg signed [75:0] accumulator;

    // Round Q44 back to Q16.
    wire signed [75:0] rounded;
    wire signed [75:0] section_result_wide;
    wire signed [39:0] section_result;

    assign rounded =
        accumulator + 76'sd134217728;

    assign section_result_wide = rounded >>> 28;

    assign section_result = section_result_wide[39:0];

    // Convert Q16 to integer ADC counts.
    wire signed [39:0] output_integer;

    assign output_integer =
        ($signed(section_result) + 40'sd32768) >>> 16;

    assign busy = (state != IDLE);

    // ---------------------------------------
    // 7. Main filter processing
    // ---------------------------------------

    integer i;

    always @(posedge clk) begin

        filtered_valid <= 1'b0;

        if (rst) begin

            state <= IDLE;
            section <= 0;
            tap <= 0;

            initial_baseline <= 0;
            baseline_valid <= 0;

            section_in <= 0;
            accumulator <= 0;

            filtered_sample <= 0;
            filtered_valid <= 0;
            overrun <= 0;

            for (i = 0; i < 4; i = i + 1) begin
                x1[i] <= 0;
                x2[i] <= 0;
                y1[i] <= 0;
                y2[i] <= 0;
            end

        end else begin

            // Flag a new sample arriving while busy.
            if (sample_valid && state != IDLE)
                overrun <= 1'b1;

            case (state)

                // ---------------------------------
                // Wait for a new PPG measurement
                // ---------------------------------

                IDLE: begin

                    if (sample_valid) begin

                        if (!baseline_valid) begin
                            initial_baseline <= raw_ppg;
                            baseline_valid <= 1'b1;
                        end

                        section_in <= {
                            {4{centered_sample[19]}},
                            centered_sample,
                            16'b0
                        };

                        section <= 0;
                        tap <= 0;
                        accumulator <= 0;

                        state <= MAC;

                    end
                end

                // ---------------------------------
                // Multiply and accumulate
                // ---------------------------------

                MAC: begin

                    accumulator <=
                        accumulator + product_extended;

                    if (tap == 3'd4)
                        state <= COMMIT;
                    else
                        tap <= tap + 1'b1;

                end

                // ---------------------------------
                // Update filter history
                // ---------------------------------

                COMMIT: begin

                    x2[section] <= x1[section];
                    x1[section] <= section_in;

                    y2[section] <= y1[section];
                    y1[section] <= section_result;

                    if (section == 2'd3) begin

                        filtered_sample <=
                            output_integer[23:0];

                        filtered_valid <= 1'b1;

                        state <= IDLE;

                    end else begin

                        section_in <= section_result;
                        section <= section + 1'b1;

                        tap <= 0;
                        accumulator <= 0;

                        state <= MAC;

                    end
                end

                default: state <= IDLE;

            endcase
        end
    end

endmodule
