"""
EC551 PPG Vital Signs Dashboard

Without FPGA:
    py ppg_monitor_dashboard.py

With FPGA UART (future):
    py ppg_monitor_dashboard.py --port COM5

Recorded mode reads PPG_Sampling directly.

Processing:
    Raw IR
      -> Fixed-point Butterworth filter
      -> Autocorrelation BPM detector
      -> Live dashboard
"""

import argparse
import queue
import re
import threading
import time

from collections import deque

import matplotlib.pyplot as plt
from matplotlib.animation import FuncAnimation

import numpy as np

from scipy.signal import (
    butter,
    correlate,
    find_peaks,
    sosfiltfilt
)

from virtual_ppg_sensor import (
    FS,
    FixedPointButterworth,
    choose_recording,
    load_recording
)


# ==========================================
# 1. SETTINGS
# ==========================================

WINDOW_SECONDS = 10

# Hold previous BPM for 5 seconds when
# the current signal is unreliable.
HOLD_SECONDS = 5


# ==========================================
# 2. FPGA UART FRAME FORMAT
# ==========================================

# Expected future FPGA UART format:
#
# M,sequence,RED,IR,FILTERED_IR,BPM,VALID
#
# All fields except VALID are hexadecimal.
#
# This format is for the planned monitor
# UART module, not the old raw-only UART.

UART_FRAME = re.compile(
    rb"M,([0-9A-Fa-f]{4}),"
    rb"([0-9A-Fa-f]{5}),"
    rb"([0-9A-Fa-f]{5}),"
    rb"([0-9A-Fa-f]{6}),"
    rb"([0-9A-Fa-f]{2}),"
    rb"([01])"
)


def parse_monitor_frame(raw_line):

    match = UART_FRAME.fullmatch(
        raw_line.strip()
    )

    if match is None:
        return None

    seq, red, ir, filtered, bpm, valid = (
        int(field, 16)
        for field in match.groups()
    )

    # MAX30102 uses 18-bit ADC values.
    if red > 262143 or ir > 262143:
        return None

    # Convert signed 24-bit filtered value.
    if filtered & 0x800000:
        filtered -= 0x1000000

    return (
        seq,
        red,
        ir,
        filtered,
        bpm,
        bool(valid)
    )


# ==========================================
# 3. AUTOCORRELATION BPM DETECTOR
# ==========================================

class PeakBpmModel:

    def __init__(self):

        self.count = 0

        self.bpm = 0
        self.valid = False

        # Store latest 8 seconds of
        # filtered IR samples.
        self.buffer = deque(
            maxlen=8 * FS
        )

        # Store latest 5 accepted BPM estimates.
        self.recent_bpm = deque(
            maxlen=5
        )

        # Last confirmed BPM sample number.
        self.last_good = 0

        # Used to confirm large BPM changes.
        self.pending = None
        self.pending_count = 0

        # Additional bandpass used only
        # for heartbeat rhythm estimation.
        #
        # The original Butterworth is still
        # used for the displayed filtered IR.

        self.sos = butter(
            2,
            [0.65, 2.5],
            btype="bandpass",
            fs=FS,
            output="sos"
        )

    # ======================================
    # PROCESS ONE FILTERED SAMPLE
    # ======================================

    def push(self, filtered):

        self.buffer.append(
            int(filtered)
        )

        self.count += 1

        # ==================================
        # 1. UPDATE BPM ONCE PER SECOND
        # ==================================

        if self.count % FS != 0:
            return self.bpm, self.valid

        # Wait for 7 seconds of data.
        if len(self.buffer) < 7 * FS:

            self.valid = False

            return self.bpm, False

        signal = np.asarray(
            self.buffer,
            dtype=float
        )

        # ==================================
        # 2. CHECK SIGNAL QUALITY
        # ==================================

        p5, p95 = np.percentile(
            signal,
            [5, 95]
        )

        amplitude = p95 - p5

        # Reject weak signal or unusually
        # large motion/contact artifacts.

        if (
            amplitude < 25
            or amplitude > 2500
            or np.max(np.abs(signal)) >
            max(1000, 8 * amplitude)
        ):

            self.valid = False

            self.pending = None
            self.pending_count = 0

            return self.bpm, False

        # ==================================
        # 3. PREPARE HEARTBEAT WAVEFORM
        # ==================================

        # Apply narrower bandpass to emphasize
        # the approximate heartbeat frequency.

        x = sosfiltfilt(
            self.sos,
            signal
        )

        # Remove mean.
        x = x - np.mean(x)

        signal_power = np.dot(x, x)

        if signal_power < 1e-6:

            self.valid = False

            return self.bpm, False

        # ==================================
        # 4. CALCULATE AUTOCORRELATION
        # ==================================

        # Autocorrelation measures how closely
        # the signal resembles itself after
        # shifting it by different amounts.

        ac = correlate(
            x,
            x,
            mode="full",
            method="fft"
        )

        # Keep only nonnegative shifts.
        ac = ac[len(x) - 1:]

        # At 100 Hz:
        #
        # 150 BPM -> 40 samples per beat
        #  40 BPM -> 150 samples per beat

        lags = np.arange(40, 151)

        # Normalize correlation scores.
        scores = (
            ac[lags]
            / signal_power
            * len(x)
            / (len(x) - lags)
        )

        # ==================================
        # 5. FIND REPEATING RHYTHMS
        # ==================================

        peaks, _ = find_peaks(
            scores,
            distance=10
        )

        # Require meaningful periodicity.
        peaks = [
            int(i)
            for i in peaks
            if scores[i] >= 0.24
        ]

        if not peaks:

            self.valid = False

            return self.bpm, False

        # ==================================
        # 6. CHECK HALF-RATE AMBIGUITY
        # ==================================

        # Autocorrelation can mistakenly
        # detect every second heartbeat.
        #
        # For example:
        # Actual = 80 BPM
        # Detected = 40 BPM
        #
        # Check for a credible peak at
        # approximately half the long lag.

        for index in list(peaks):

            long_lag = int(
                lags[index]
            )

            half_lag = long_lag // 2

            if (
                long_lag < 110
                or half_lag < 40
            ):
                continue

            nearest = int(
                np.argmin(
                    np.abs(lags - half_lag)
                )
            )

            neighborhood = np.arange(
                max(0, nearest - 3),
                min(len(scores), nearest + 4)
            )

            short_index = int(
                neighborhood[
                    np.argmax(
                        scores[neighborhood]
                    )
                ]
            )

            if (
                scores[short_index] > 0.22
                and scores[short_index] >=
                0.65 * scores[index]
            ):

                peaks.remove(index)

                if short_index not in peaks:
                    peaks.append(short_index)

        # ==================================
        # 7. SELECT BEST HEARTBEAT RHYTHM
        # ==================================

        candidates = []

        for index in peaks:

            candidate = (
                60 * FS
            ) / lags[index]

            score = float(
                scores[index]
            )

            # Prefer an estimate close to the
            # previous accepted BPM.

            if (
                self.last_good
                and self.count - self.last_good
                <= 8 * FS
                and abs(candidate - self.bpm)
                <= max(14, 0.22 * self.bpm)
            ):

                score += 0.20

            candidates.append((
                score,
                float(candidate)
            ))

        candidates.sort(
            reverse=True
        )

        candidate = candidates[0][1]

        # ==================================
        # 8. CHECK SUDDEN BPM CHANGES
        # ==================================

        # Require two similar estimates
        # before accepting a large change.

        if (
            self.last_good
            and self.count - self.last_good
            <= 8 * FS
            and abs(candidate - self.bpm) > 18
        ):

            if (
                self.pending is not None
                and abs(
                    candidate - self.pending
                ) < 9
            ):

                self.pending_count += 1

            else:

                self.pending = candidate
                self.pending_count = 1

            # Wait for confirmation.
            if self.pending_count < 2:

                self.valid = False

                return self.bpm, False

            # Confirmed large change:
            # clear old smoothing history.
            self.recent_bpm.clear()

        self.pending = None
        self.pending_count = 0

        # ==================================
        # 9. RESET OLD HISTORY IF NEEDED
        # ==================================

        if (
            self.last_good
            and self.count - self.last_good
            > 8 * FS
        ):

            self.recent_bpm.clear()

        # ==================================
        # 10. SMOOTH THE BPM ESTIMATE
        # ==================================

        self.recent_bpm.append(
            candidate
        )

        self.bpm = round(
            float(
                np.median(self.recent_bpm)
            )
        )

        self.valid = True

        self.last_good = self.count

        return self.bpm, True


# ==========================================
# 4. LIVE DASHBOARD
# ==========================================

class Dashboard:

    def __init__(self, source_name):

        # Keep latest 10 seconds for graphs.
        self.points = deque(
            maxlen=FS * WINDOW_SECONDS
        )

        self.count = 0

        self.bpm = 0
        self.valid = False

        self.last_good_bpm = None
        self.last_good_sample = None

        self.held = False

        # ==================================
        # CREATE FOUR GRAPHS
        # ==================================

        self.fig, self.axes = plt.subplots(
            4,
            1,
            figsize=(12, 9),
            sharex=True,
            gridspec_kw={
                "height_ratios": [
                    1,
                    1,
                    1.5,
                    0.65
                ]
            }
        )

        self.fig.suptitle(
            "EC551 | PPG Vital Signs Dashboard",
            fontsize=17,
            weight="bold"
        )

        self.subtitle = self.fig.text(
            0.5,
            0.94,
            source_name,
            ha="center",
            fontsize=10
        )

        # Large BPM display.
        self.bpm_label = self.fig.text(
            0.05,
            0.91,
            "BPM: --",
            fontsize=17,
            weight="bold"
        )

        # Signal status display.
        self.status = self.fig.text(
            0.54,
            0.91,
            "Acquiring heartbeat...",
            fontsize=10
        )

        names = (
            ("Raw RED", "ADC counts"),
            ("Raw IR", "ADC counts"),
            (
                "Butterworth-filtered IR (0.5-4 Hz)",
                "ADC counts"
            ),
            ("Heart rate", "BPM")
        )

        self.lines = []

        for ax, (name, units) in zip(
            self.axes,
            names
        ):

            line, = ax.plot(
                [],
                [],
                linewidth=1.3
            )

            self.lines.append(
                line
            )

            ax.set_ylabel(
                f"{name}\n{units}",
                fontsize=9
            )

            ax.grid(
                alpha=0.25
            )

        # ==================================
        # HELD BPM GRAPH
        # ==================================

        # Orange dashed line = old estimate.
        # It is not a new heart-rate reading.

        self.held_line, = self.axes[-1].plot(
            [],
            [],
            "--",
            color="darkorange",
            linewidth=2,
            label="Previous BPM (held)"
        )

        self.axes[-1].legend(
            loc="upper right",
            fontsize=8
        )

        self.axes[-1].set_ylim(
            35,
            185
        )

        self.axes[-1].set_xlabel(
            "Time (seconds)"
        )

        self.fig.subplots_adjust(
            top=0.85,
            bottom=0.07,
            hspace=0.29
        )

    # ======================================
    # ADD ONE NEW MEASUREMENT
    # ======================================

    def add(
        self,
        red,
        ir,
        filtered,
        bpm,
        valid
    ):

        t = self.count / FS

        self.bpm = int(bpm)
        self.valid = bool(valid)

        self.held = False

        # Valid current BPM.
        if self.valid:

            self.last_good_bpm = self.bpm
            self.last_good_sample = self.count

            valid_y = float(self.bpm)
            held_y = float("nan")

        # Hold previous BPM for 5 seconds.
        elif (
            self.last_good_sample is not None
            and self.count - self.last_good_sample
            <= HOLD_SECONDS * FS
        ):

            valid_y = float("nan")
            held_y = float(self.last_good_bpm)

            self.held = True

        # No reliable BPM available.
        else:

            valid_y = float("nan")
            held_y = float("nan")

        self.points.append((
            t,
            int(red),
            int(ir),
            int(filtered),
            valid_y,
            held_y
        ))

        self.count += 1

    # ======================================
    # UPDATE THE LIVE GRAPHS
    # ======================================

    def refresh_plot(self):

        if not self.points:
            return self.lines + [self.held_line]

        points = list(self.points)

        x = [
            row[0]
            for row in points
        ]

        # Update four plots.
        for j, ax in enumerate(self.axes):

            y = [
                row[j + 1]
                for row in points
            ]

            self.lines[j].set_data(x, y)

            # Auto-scale PPG signals.
            if j < 3:

                margin = max(
                    1,
                    0.13 * (max(y) - min(y))
                )

                ax.set_ylim(
                    min(y) - margin,
                    max(y) + margin
                )

            ax.set_xlim(
                max(0, x[-1] - WINDOW_SECONDS),
                max(WINDOW_SECONDS, x[-1] + 0.01)
            )

        # Update dashed orange BPM plot.
        held_values = [
            row[5]
            for row in points
        ]

        self.held_line.set_data(
            x,
            held_values
        )

        # ==================================
        # UPDATE BPM LABEL
        # ==================================

        if self.valid:

            self.bpm_label.set_text(
                f"BPM: {self.bpm}"
            )

            self.status.set_text(
                "Estimated BPM (experimental)"
            )

        elif self.held:

            self.bpm_label.set_text(
                f"BPM: {self.last_good_bpm} (last)"
            )

            self.status.set_text(
                "Signal uncertain; showing previous estimate"
            )

        else:

            self.bpm_label.set_text(
                "BPM: --"
            )

            self.status.set_text(
                "Acquiring rhythm / signal not reliable"
            )

        return self.lines + [self.held_line]


# ==========================================
# 5. RECORDING PLAYBACK MODE
# ==========================================

def demo_mode(path):

    # Read original PPG_Sampling CSV.
    samples = load_recording(path)

    # Create fixed-point Butterworth filter.
    ir_filter = FixedPointButterworth()

    # Create autocorrelation BPM detector.
    bpm_detector = PeakBpmModel()

    # Create dashboard.
    dash = Dashboard(
        f"RECORDED PLAYBACK: {path.stem} "
        "(Python processing)"
    )

    index = 0
    start = None

    # ======================================
    # UPDATE GRAPH IN REAL TIME
    # ======================================

    def update(_):

        nonlocal index, start

        if start is None:
            start = time.perf_counter()

        elapsed = (
            time.perf_counter() - start
        )

        # Replay at 100 samples per second.
        due = min(
            len(samples),
            int(elapsed * FS) + 1
        )

        # Process all samples due.
        while index < due:

            red, ir = samples[index]

            # Step 1: Butterworth filtering.
            filtered_ir = ir_filter.push(ir)

            # Step 2: BPM estimation.
            bpm, valid = bpm_detector.push(
                filtered_ir
            )

            # Step 3: Update dashboard.
            dash.add(
                red,
                ir,
                filtered_ir,
                bpm,
                valid
            )

            index += 1

        # Stop when recording is complete.
        if index == len(samples):

            dash.subtitle.set_text(
                f"COMPLETE: {index:,} samples | "
                f"{path.stem}"
            )

            animation.event_source.stop()

        return dash.refresh_plot()

    animation = FuncAnimation(
        dash.fig,
        update,
        interval=50,
        cache_frame_data=False
    )

    plt.show()


# ==========================================
# 6. LIVE FPGA UART MODE
# ==========================================

def serial_mode(port):

    # This is for our future expanded Verilog
    # UART transmitter with M-format frames.

    events = queue.Queue()
    stop = threading.Event()

    dash = Dashboard(
        f"LIVE FPGA UART: {port} at 115200 baud"
    )

    # ======================================
    # READ SERIAL DATA
    # ======================================

    def reader():

        try:

            import serial

            with serial.Serial(
                port,
                115200,
                timeout=0.2
            ) as stream:

                while not stop.is_set():

                    line = stream.readline()

                    frame = parse_monitor_frame(
                        line
                    )

                    if frame is not None:

                        events.put(
                            frame
                        )

        except Exception as error:

            events.put((
                "ERROR",
                str(error)
            ))

    thread = threading.Thread(
        target=reader,
        daemon=True
    )

    thread.start()

    # ======================================
    # UPDATE FPGA DATA
    # ======================================

    def update(_):

        for _ in range(1000):

            try:

                frame = events.get_nowait()

            except queue.Empty:
                break

            if frame[0] == "ERROR":

                dash.subtitle.set_text(
                    "Serial error: " + frame[1]
                )

                break

            seq, red, ir, filtered, bpm, valid = frame

            # The FPGA will have already
            # calculated filtered IR and BPM.
            #
            # Python only displays the values.

            dash.add(
                red,
                ir,
                filtered,
                bpm,
                valid
            )

        return dash.refresh_plot()

    animation = FuncAnimation(
        dash.fig,
        update,
        interval=50,
        cache_frame_data=False
    )

    try:

        plt.show()

    finally:

        stop.set()

        thread.join(
            timeout=0.5
        )


# ==========================================
# 7. MAIN PROGRAM
# ==========================================

def main():

    parser = argparse.ArgumentParser(
        description="EC551 PPG Monitor"
    )

    parser.add_argument(
        "--port",
        help="Future FPGA USB-UART port, e.g. COM5"
    )

    args = parser.parse_args()

    # FPGA mode.
    if args.port:

        serial_mode(
            args.port
        )

    # Recorded playback mode.
    else:

        path = choose_recording()

        if path is not None:

            demo_mode(
                path
            )


# ==========================================
# 8. RUN PROGRAM
# ==========================================

if __name__ == "__main__":

    try:
        main()

    except (OSError, ValueError) as error:

        print(
            "Error:",
            error
        )