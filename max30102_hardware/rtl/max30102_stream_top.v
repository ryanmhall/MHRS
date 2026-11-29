`timescale 1ns/1ps

// Keep the working sensor/LED test and add USB-UART output on FPGA pin D4.
module max30102_stream_top #(
    parameter integer CLK_HZ=100000000,
    parameter integer I2C_TICK_CYCLES=250
)(
    input wire clk, reset,
    inout wire scl, sda,
    output wire [15:0] led,
    output wire uart_tx
);
    wire [15:0] sensor_led;
    wire [17:0] red, ir;
    wire sample_valid, overrun;
    (* ASYNC_REG="TRUE" *) reg [1:0] reset_sync=0;
    always @(posedge clk) reset_sync<={reset_sync[0],reset};

    max30102_stream_sensor #(
        .CLK_HZ(CLK_HZ), .I2C_TICK_CYCLES(I2C_TICK_CYCLES)
    ) sensor (
        .clk(clk),.reset(reset),.scl(scl),.sda(sda),.led(sensor_led),
        .sample_valid(sample_valid),.red_out(red),.ir_out(ir)
    );
    max30102_csv_uart #(.CLK_HZ(CLK_HZ)) sender (
        .clk(clk),.rst(reset_sync[1]),.sample_valid(sample_valid),
        .red(red),.ir(ir),.tx(uart_tx),.overrun(overrun)
    );
    assign led={sensor_led[15] && !overrun,
                sensor_led[14] || overrun,sensor_led[13:0]};
endmodule

// 115200 baud, 8 data bits, no parity, 1 stop bit, no flow control.
// One ASCII line per sample: P,ssss,rrrrr,iiiii\n (hexadecimal fields).
// Sequence increments on every sample, including a dropped TX sample.
module max30102_csv_uart #(
    parameter integer CLK_HZ=100000000,
    parameter integer BAUD=115200
)(
    input wire clk, rst, sample_valid,
    input wire [17:0] red, ir,
    output wire tx,
    output reg overrun=0
);
    localparam integer BIT_CYCLES=(CLK_HZ+BAUD/2)/BAUD;
    reg frame_busy=0, bit_busy=0;
    reg [15:0] sequence_number=0, saved_sequence=0;
    reg [19:0] saved_red=0, saved_ir=0;
    reg [4:0] byte_index=0;
    reg [3:0] bit_index=0;
    reg [9:0] shift=10'h3FF;
    reg [31:0] baud_count=0;
    reg [7:0] character;

    function [7:0] hex_digit;
        input [3:0] digit;
        begin hex_digit=(digit<10) ? (8'h30+digit) : (8'h41+digit-10); end
    endfunction
    always @* begin
        case(byte_index)
            0: character="P";
            1,6,12: character=",";
            2: character=hex_digit(saved_sequence[15:12]);
            3: character=hex_digit(saved_sequence[11:8]);
            4: character=hex_digit(saved_sequence[7:4]);
            5: character=hex_digit(saved_sequence[3:0]);
            7: character=hex_digit(saved_red[19:16]);
            8: character=hex_digit(saved_red[15:12]);
            9: character=hex_digit(saved_red[11:8]);
            10: character=hex_digit(saved_red[7:4]);
            11: character=hex_digit(saved_red[3:0]);
            13: character=hex_digit(saved_ir[19:16]);
            14: character=hex_digit(saved_ir[15:12]);
            15: character=hex_digit(saved_ir[11:8]);
            16: character=hex_digit(saved_ir[7:4]);
            17: character=hex_digit(saved_ir[3:0]);
            default: character=8'h0A;
        endcase
    end
    assign tx=bit_busy ? shift[0] : 1'b1;

    always @(posedge clk) begin
        if(rst) begin
            frame_busy<=0; bit_busy<=0; overrun<=0;
            sequence_number<=0; saved_sequence<=0; saved_red<=0; saved_ir<=0;
            byte_index<=0; bit_index<=0; shift<=10'h3FF; baud_count<=0;
        end else begin
            if(sample_valid) begin
                sequence_number<=sequence_number+1;
                if(frame_busy) overrun<=1;
                else begin
                    saved_sequence<=sequence_number;
                    saved_red<={2'b00,red}; saved_ir<={2'b00,ir};
                    byte_index<=0; frame_busy<=1;
                end
            end
            if(bit_busy) begin
                if(baud_count==0) begin
                    baud_count<=BIT_CYCLES-1;
                    if(bit_index==9) begin
                        bit_busy<=0;
                        if(byte_index==18) frame_busy<=0;
                        else byte_index<=byte_index+1;
                    end else begin
                        shift<={1'b1,shift[9:1]}; bit_index<=bit_index+1;
                    end
                end else baud_count<=baud_count-1;
            end else if(frame_busy) begin
                shift<={1'b1,character,1'b0}; bit_index<=0;
                baud_count<=BIT_CYCLES-1; bit_busy<=1;
            end
        end
    end
endmodule

`timescale 1ns / 1ps

// Sensor core derived from the working Nexys A7 LED test; exposes paired raw samples.
// LED15: configured; LED14: error; LED13: sample activity (NOT heartbeat).
// LED12: near ADC saturation. LED0..5: RED bar; LED6..11: IR bar.
module max30102_stream_sensor #(
    parameter integer CLK_HZ = 100000000,
    parameter integer I2C_TICK_CYCLES = 250
)(
    input wire clk,
    input wire reset,
    inout wire scl,
    inout wire sda,
    output wire [15:0] led,
    output reg sample_valid=0,
    output wire [17:0] red_out, ir_out
);
    localparam BOOT=0, ISSUE=1, WAIT_RESULT=2,
               RESET_DELAY=3, POLL_DELAY=4, HALT=5;
    localparam ID=0, SOFT_RESET=1, CHECK_RESET=2,
               CONFIG_WRITE=3, CONFIG_CHECK=4, POINTERS=5, SAMPLE=6;
    reg [2:0] state=BOOT, job=ID;
    reg [3:0] config_index=0, reset_tries=0;
    reg [31:0] delay_count=0, no_data_count=0;
    reg ready=0, error=0;
    reg [17:0] red_sample=0, ir_sample=0;
    reg [5:0] sample_count=0;
    reg go=0;
    reg [7:0] address=0, write_data=0;
    reg [2:0] read_count=0;
    wire done, bus_error;
    wire [47:0] read_data;
    (* ASYNC_REG="TRUE" *) reg [1:0] reset_sync=0;
    wire rst=reset_sync[1];
    always @(posedge clk) reset_sync <= {reset_sync[0],reset};

    // Configure while shut down; enable sampling only at the final step.
    function [15:0] config_word;
        input [3:0] index;
        begin
            case(index)
                0: config_word=16'h0983;
                1: config_word=16'h0200;
                2: config_word=16'h0300;
                3: config_word=16'h0400;
                4: config_word=16'h0500;
                5: config_word=16'h0600;
                6: config_word=16'h080F; // No averaging, no rollover
                7: config_word=16'h0A27; // 100 Hz, 18 bits, 4096 nA
                8: config_word=16'h0C1F; // Red LED: nominal 6.2 mA
                9: config_word=16'h0D1F; // IR LED: nominal 6.2 mA
                default: config_word=16'h0903; // Red + IR sampling
            endcase
        end
    endfunction
    wire [15:0] setting=config_word(config_index);
    wire got_sample=(state==WAIT_RESULT && done && !bus_error && job==SAMPLE);
    assign red_out=red_sample;
    assign ir_out=ir_sample;
    always @(posedge clk) begin
        if(rst) sample_valid<=0;
        else sample_valid<=got_sample;
    end
    wire near_full=(red_sample>=18'd258048 || ir_sample>=18'd258048);
    assign led[15]=ready && !error;
    assign led[14]=error;
    assign led[13]=sample_count[5] && ready && !error;
    assign led[12]=near_full && ready && !error;
    genvar n;
    generate for(n=0;n<6;n=n+1) begin: bars
        // Coarse logarithmic bars: 2048, 4096, ... 65536 counts.
        assign led[n]=(red_sample >= (18'd2048 << n)) && ready && !error;
        assign led[n+6]=(ir_sample >= (18'd2048 << n)) && ready && !error;
    end endgenerate

    max30102_stream_i2c_transfer #(.TICK_CYCLES(I2C_TICK_CYCLES)) bus (
        .clk(clk), .rst(rst), .go(go), .address(address),
        .write_data(write_data), .read_count(read_count),
        .done(done), .error(bus_error), .read_data(read_data),
        .scl(scl), .sda(sda)
    );

    always @(posedge clk) begin
        go<=0;
        if(rst) begin
            state<=BOOT; job<=ID; config_index<=0; reset_tries<=0;
            delay_count<=0; no_data_count<=0; ready<=0; error<=0;
            red_sample<=0; ir_sample<=0; sample_count<=0;
            address<=0; write_data<=0; read_count<=0;
        end else begin
            if(!ready || got_sample) no_data_count<=0;
            else if(!error) no_data_count<=no_data_count+1;

            // Missing samples for one second is an error, not a valid zero.
            if(ready && !error && !got_sample && no_data_count>=CLK_HZ-1) begin
                error<=1; state<=HALT;
            end else case(state)
                BOOT: begin
                    if(delay_count>=CLK_HZ/10-1) begin
                        delay_count<=0; state<=ISSUE;
                    end else delay_count<=delay_count+1;
                end
                ISSUE: begin
                    go<=1; state<=WAIT_RESULT;
                    write_data<=0; read_count<=1;
                    case(job)
                        ID: address<=8'hFF;
                        SOFT_RESET: begin
                            address<=8'h09; write_data<=8'h40; read_count<=0;
                        end
                        CHECK_RESET: address<=8'h09;
                        CONFIG_WRITE, CONFIG_CHECK: begin
                            address<=setting[15:8]; write_data<=setting[7:0];
                            read_count<=(job==CONFIG_WRITE) ? 0 : 1;
                        end
                        POINTERS: begin address<=8'h04; read_count<=3; end
                        SAMPLE: begin address<=8'h07; read_count<=6; end
                        default: begin go<=0; error<=1; state<=HALT; end
                    endcase
                end
                WAIT_RESULT: if(done) begin
                    state<=ISSUE;
                    if(bus_error) begin error<=1; state<=HALT; end
                    else case(job)
                        ID: begin
                            if(read_data[7:0]!=8'h15) begin error<=1; state<=HALT; end
                            else job<=SOFT_RESET;
                        end
                        SOFT_RESET: begin
                            job<=CHECK_RESET; delay_count<=0; state<=RESET_DELAY;
                        end
                        CHECK_RESET: begin
                            if(read_data[6]) begin
                                if(reset_tries==9) begin error<=1; state<=HALT; end
                                else begin
                                    reset_tries<=reset_tries+1;
                                    delay_count<=0; state<=RESET_DELAY;
                                end
                            end else job<=CONFIG_WRITE;
                        end
                        CONFIG_WRITE: job<=CONFIG_CHECK;
                        CONFIG_CHECK: begin
                            if(read_data[7:0]!=setting[7:0]) begin
                                error<=1; state<=HALT;
                            end else if(config_index==10) begin
                                ready<=1; job<=POINTERS;
                                delay_count<=0; state<=POLL_DELAY;
                            end else begin
                                config_index<=config_index+1; job<=CONFIG_WRITE;
                            end
                        end
                        POINTERS: begin
                            if(read_data[12:8]!=0) begin error<=1; state<=HALT; end
                            else if(read_data[20:16]!=read_data[4:0]) job<=SAMPLE;
                            else begin delay_count<=0; state<=POLL_DELAY; end
                        end
                        SAMPLE: begin
                            red_sample<=read_data[41:24];
                            ir_sample<=read_data[17:0];
                            sample_count<=sample_count+1;
                            job<=POINTERS; delay_count<=0; state<=POLL_DELAY;
                        end
                        default: begin error<=1; state<=HALT; end
                    endcase
                end
                RESET_DELAY: begin
                    if(delay_count>=CLK_HZ/100-1) begin
                        delay_count<=0; state<=ISSUE;
                    end else delay_count<=delay_count+1;
                end
                POLL_DELAY: begin
                    if(delay_count>=CLK_HZ/1000-1) begin
                        delay_count<=0; state<=ISSUE;
                    end else delay_count<=delay_count+1;
                end
                HALT: go<=0;
                default: begin error<=1; state<=HALT; end
            endcase
        end
    end
endmodule

// One register write, or a repeated-START read of 1..6 bytes.
// Open-drain outputs, clock-stretch timeout, and stuck-SDA bus recovery.
module max30102_stream_i2c_transfer #(
    parameter integer TICK_CYCLES=250,
    parameter integer TIMEOUT_TICKS=4000
)(
    input wire clk, rst, go,
    input wire [7:0] address, write_data,
    input wire [2:0] read_count,
    output reg done=0,
    output reg error=0,
    output reg [47:0] read_data=0,
    inout wire scl, sda
);
    localparam IDLE=0, FREE=1, START_A=2, START_B=3, START_C=4,
        TX_SETUP=5, TX_HIGH=6, TX_WAIT=7, TX_HOLD=8, TX_LOW=9,
        ACK_SETUP=10, ACK_HIGH=11, ACK_WAIT=12, ACK_HOLD=13, ACK_LOW=14,
        REP_SETUP=15, REP_HIGH=16, REP_WAIT=17, REP_DELAY=18,
        REP_START=19, REP_HOLD=20, REP_LOW=21,
        RX_SETUP=22, RX_HIGH=23, RX_WAIT=24, RX_HOLD=25, RX_LOW=26,
        MA_SETUP=27, MA_HIGH=28, MA_WAIT=29, MA_HOLD=30, MA_LOW=31,
        STOP_SETUP=32, STOP_HIGH=33, STOP_WAIT=34, STOP_HOLD=35,
        STOP_RELEASE=36, STOP_DONE=37,
        CLEAR_SETUP=38, CLEAR_HIGH=39, CLEAR_WAIT=40,
        CLEAR_HOLD=41, CLEAR_LOW=42;
    reg [5:0] state=IDLE;
    reg [31:0] tick_count=0, timeout_count=0;
    reg scl_low=0, sda_low=0;
    reg [7:0] reg_address=0, payload=0, tx=0;
    reg [2:0] length=0, byte_index=0, bit_index=7;
    reg [1:0] stage=0;
    reg clearing=0, tried_clear=0;
    reg [3:0] clear_count=0;
    (* ASYNC_REG="TRUE" *) reg [1:0] scl_sync=2'b11, sda_sync=2'b11;
    wire tick=(tick_count==TICK_CYCLES-1);
    wire last_byte=(byte_index+1==length);
    wire waiting=(state==FREE || state==TX_WAIT || state==ACK_WAIT ||
        state==REP_WAIT || state==RX_WAIT || state==MA_WAIT ||
        state==STOP_WAIT || state==CLEAR_WAIT) && !scl_sync[1];
    assign scl=scl_low ? 1'b0 : 1'bz;
    assign sda=sda_low ? 1'b0 : 1'bz;

    always @(posedge clk) begin
        scl_sync<={scl_sync[0],scl}; sda_sync<={sda_sync[0],sda};
        if(rst || tick) tick_count<=0;
        else tick_count<=tick_count+1;
    end

    always @(posedge clk) begin
        done<=0;
        if(rst) begin
            state<=IDLE; error<=0; read_data<=0; timeout_count<=0;
            scl_low<=0; sda_low<=0; reg_address<=0; payload<=0;
            tx<=0; length<=0; byte_index<=0; bit_index<=7; stage<=0;
            clearing<=0; tried_clear<=0; clear_count<=0;
        end else if(state==IDLE) begin
            scl_low<=0; sda_low<=0;
            if(go) begin
                reg_address<=address; payload<=write_data; length<=read_count;
                tx<=8'hAE; bit_index<=7; byte_index<=0; stage<=0;
                error<=0; read_data<=0; timeout_count<=0;
                clearing<=0; tried_clear<=0; clear_count<=0; state<=FREE;
            end
        end else if(tick) begin
            if(waiting) begin
                if(timeout_count>=TIMEOUT_TICKS-1) begin
                    error<=1; done<=1; scl_low<=0; sda_low<=0; state<=IDLE;
                end else timeout_count<=timeout_count+1;
            end else begin
                timeout_count<=0;
                case(state)
                    FREE: begin
                        if(sda_sync[1]) state<=START_A;
                        else if(!tried_clear) begin
                            tried_clear<=1; clearing<=1; clear_count<=0;
                            scl_low<=1; state<=CLEAR_SETUP;
                        end else begin error<=1; done<=1; state<=IDLE; end
                    end
                    START_A: begin sda_low<=1; state<=START_B; end
                    START_B: state<=START_C;
                    START_C: begin scl_low<=1; state<=TX_SETUP; end
                    TX_SETUP: begin sda_low<=!tx[bit_index]; state<=TX_HIGH; end
                    TX_HIGH: begin scl_low<=0; state<=TX_WAIT; end
                    TX_WAIT: state<=TX_HOLD;
                    TX_HOLD: state<=TX_LOW;
                    TX_LOW: begin
                        scl_low<=1;
                        if(bit_index==0) state<=ACK_SETUP;
                        else begin bit_index<=bit_index-1; state<=TX_SETUP; end
                    end
                    ACK_SETUP: begin sda_low<=0; state<=ACK_HIGH; end
                    ACK_HIGH: begin scl_low<=0; state<=ACK_WAIT; end
                    ACK_WAIT: begin
                        if(sda_sync[1]) error<=1;
                        state<=ACK_HOLD;
                    end
                    ACK_HOLD: state<=ACK_LOW;
                    ACK_LOW: begin
                        scl_low<=1; bit_index<=7;
                        if(error) state<=STOP_SETUP;
                        else case(stage)
                            0: begin tx<=reg_address; stage<=1; state<=TX_SETUP; end
                            1: if(length!=0) state<=REP_SETUP;
                               else begin tx<=payload; stage<=3; state<=TX_SETUP; end
                            2: state<=RX_SETUP;
                            default: state<=STOP_SETUP;
                        endcase
                    end
                    REP_SETUP: begin sda_low<=0; state<=REP_HIGH; end
                    REP_HIGH: begin scl_low<=0; state<=REP_WAIT; end
                    REP_WAIT: state<=REP_DELAY;
                    REP_DELAY: state<=REP_START;
                    REP_START: begin sda_low<=1; state<=REP_HOLD; end
                    REP_HOLD: state<=REP_LOW;
                    REP_LOW: begin
                        scl_low<=1; tx<=8'hAF; stage<=2; bit_index<=7; state<=TX_SETUP;
                    end
                    RX_SETUP: begin sda_low<=0; state<=RX_HIGH; end
                    RX_HIGH: begin scl_low<=0; state<=RX_WAIT; end
                    RX_WAIT: begin read_data<={read_data[46:0],sda_sync[1]}; state<=RX_HOLD; end
                    RX_HOLD: state<=RX_LOW;
                    RX_LOW: begin
                        scl_low<=1;
                        if(bit_index==0) state<=MA_SETUP;
                        else begin bit_index<=bit_index-1; state<=RX_SETUP; end
                    end
                    MA_SETUP: begin sda_low<=!last_byte; state<=MA_HIGH; end
                    MA_HIGH: begin scl_low<=0; state<=MA_WAIT; end
                    MA_WAIT: state<=MA_HOLD;
                    MA_HOLD: state<=MA_LOW;
                    MA_LOW: begin
                        scl_low<=1;
                        if(last_byte) state<=STOP_SETUP;
                        else begin byte_index<=byte_index+1; bit_index<=7; state<=RX_SETUP; end
                    end
                    STOP_SETUP: begin sda_low<=1; state<=STOP_HIGH; end
                    STOP_HIGH: begin scl_low<=0; state<=STOP_WAIT; end
                    STOP_WAIT: state<=STOP_HOLD;
                    STOP_HOLD: state<=STOP_RELEASE;
                    STOP_RELEASE: begin sda_low<=0; state<=STOP_DONE; end
                    STOP_DONE: begin
                        if(clearing && sda_sync[1]) begin clearing<=0; state<=FREE; end
                        else begin
                            if(!sda_sync[1]) error<=1;
                            done<=1; state<=IDLE;
                        end
                    end
                    CLEAR_SETUP: begin sda_low<=0; state<=CLEAR_HIGH; end
                    CLEAR_HIGH: begin scl_low<=0; state<=CLEAR_WAIT; end
                    CLEAR_WAIT: state<=CLEAR_HOLD;
                    CLEAR_HOLD: state<=CLEAR_LOW;
                    CLEAR_LOW: begin
                        scl_low<=1;
                        if(clear_count==8) state<=STOP_SETUP;
                        else begin clear_count<=clear_count+1; state<=CLEAR_SETUP; end
                    end
                    default: begin
                        error<=1; done<=1; scl_low<=0; sda_low<=0; state<=IDLE;
                    end
                endcase
            end
        end
    end
endmodule
