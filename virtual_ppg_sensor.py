"""EC551 virtual MAX30102 sensor and fixed-point Butterworth filter.

Reads the original CSV recordings from PPG_Sampling/.
Run this file to view a 100 Hz virtual-sensor replay.
The main dashboard imports FixedPointButterworth and the recording helpers.
"""

import time
from collections import deque
from pathlib import Path

import matplotlib.pyplot as plt
from matplotlib.animation import FuncAnimation
import pandas as pd


ROOT = Path(__file__).resolve().parent
DATA_DIR = ROOT / "PPG_Sampling"

FS = 100
WINDOW_SECONDS = 10


# ==========================================
# BUTTERWORTH FILTER COEFFICIENTS
# ==========================================

# 0.5-4 Hz bandpass, Q28 coefficients
# Four biquad sections
# Format: (b0, b1, b2, a1, a2)

COEFF = [
    (29899, 59797, 29899, -450084510, 190804435),
    (268435456, 536870912, 268435456, -484998192, 231549662),
    (268435456, -536870912, 268435456, -518991272, 250962000),
    (268435456, -536870912, 268435456, -531403280, 263242996),
]


# ==========================================
# FIXED-POINT BUTTERWORTH FILTER
# ==========================================

class FixedPointButterworth:

    def __init__(self):
        self.baseline = None
        self.history = [[0, 0, 0, 0] for _ in COEFF]

    def push(self, raw):

        raw = int(raw)

        if self.baseline is None:
            self.baseline = raw

        # Convert to signed Q16
        x = (raw - self.baseline) << 16

        # Process through four filter sections
        for section, (b0, b1, b2, a1, a2) in enumerate(COEFF):

            x1, x2, y1, y2 = self.history[section]

            acc = (
                b0 * x
                + b1 * x1
                + b2 * x2
                - a1 * y1
                - a2 * y2
            )

            y = (acc + (1 << 27)) >> 28

            self.history[section] = [x, x1, y, y1]

            x = y

        # Convert back to ADC counts
        return (x + (1 << 15)) >> 16


# ==========================================
# FIND ALL FOUR ORIGINAL RECORDINGS
# ==========================================

def list_recordings():

    if not DATA_DIR.is_dir():
        raise FileNotFoundError(
            f"Missing folder: {DATA_DIR}"
        )

    # Ignore backup files such as "Ianleftthumb copy.csv"
    return sorted(
        path
        for path in DATA_DIR.glob("ppg_*.csv")
        if "copy" not in path.stem.lower()
    )


# ==========================================
# RECORDING SELECTION MENU
# ==========================================

def choose_recording():

    files = list_recordings()

    if not files:
        raise FileNotFoundError(
            f"No PPG CSV files in {DATA_DIR}"
        )

    print("\n========= EC551 PPG RECORDINGS =========")

    for i, path in enumerate(files, start=1):
        print(f"{i}. {path.name}")

    print("0. Exit")

    while True:

        choice = input(
            "\nChoose recording: "
        ).strip().lower()

        if choice in ("0", "q", "quit", "exit"):
            return None

        if choice.isdigit():

            number = int(choice)

            if 1 <= number <= len(files):
                return files[number - 1]

        print(
            "Please enter a number shown above, or 0 to exit."
        )


# ==========================================
# LOAD ORIGINAL PPG DATA
# ==========================================

def load_recording(path):

    df = pd.read_csv(path)

    required = {"red", "ir"}

    if df.empty or not required.issubset(df.columns):
        raise ValueError(
            f"{path.name} must contain red and ir data"
        )

    red = pd.to_numeric(
        df["red"],
        errors="raise"
    ).astype(int).tolist()

    ir = pd.to_numeric(
        df["ir"],
        errors="raise"
    ).astype(int).tolist()

    # Validate unsigned 18-bit MAX30102 readings
    for value in red + ir:

        if not 0 <= value <= 262143:
            raise ValueError(
                "MAX30102 values must be unsigned 18-bit integers"
            )

    # Warn about missing sensor samples
    if "missing_before" in df.columns:

        gaps = int(
            (df["missing_before"].fillna(0) != 0).sum()
        )

        if gaps:
            print(
                f"Warning: {gaps} rows indicate missing sensor samples."
            )

    return list(zip(red, ir))


# ==========================================
# VIRTUAL SENSOR
# ==========================================

class VirtualSensor:

    def __init__(self, path):

        self.path = path
        self.samples = load_recording(path)

        self.red_filter = FixedPointButterworth()
        self.ir_filter = FixedPointButterworth()

        self.history = deque(
            maxlen=FS * WINDOW_SECONDS
        )

        self.index = 0
        self.start = None
        self.done = False

        # Create three graphs
        self.fig, self.axes = plt.subplots(
            3,
            1,
            figsize=(12, 8),
            sharex=True
        )

        self.fig.suptitle(
            f"EC551 Virtual MAX30102 | {path.name}"
        )

        self.lines = []

        names = (
            "Raw RED",
            "Raw IR",
            "Filtered IR (0.5-4 Hz)"
        )

        for ax, name in zip(self.axes, names):

            line, = ax.plot(
                [],
                [],
                linewidth=1.2
            )

            self.lines.append(line)

            ax.set_ylabel(
                name + "\nADC counts"
            )

            ax.grid(alpha=0.25)

        self.axes[-1].set_xlabel(
            "Recording time (s)"
        )

        self.status = self.fig.text(
            0.5,
            0.015,
            "Starting...",
            ha="center"
        )

        self.fig.tight_layout(
            rect=(0, 0.04, 1, 0.96)
        )

    # ======================================
    # PROCESS SAMPLES IN REAL TIME
    # ======================================

    def update(self, _):

        if self.done:
            return self.lines

        if self.start is None:
            self.start = time.perf_counter()

        # Replay at 100 samples per second
        elapsed = time.perf_counter() - self.start

        due = min(
            len(self.samples),
            int(elapsed * FS) + 1
        )

        while self.index < due:

            red, ir = self.samples[self.index]

            self.red_filter.push(red)

            filtered_ir = self.ir_filter.push(ir)

            t = self.index / FS

            self.history.append((
                t,
                red,
                ir,
                filtered_ir
            ))

            self.index += 1

            # Print values every second
            if (
                self.index % FS == 0
                or self.index == len(self.samples)
            ):

                print(
                    f"{self.index / FS:6.2f}s | "
                    f"RED {red:6d} | "
                    f"IR {ir:6d} | "
                    f"filtered IR {filtered_ir:6d}"
                )

        # ==================================
        # UPDATE GRAPHS
        # ==================================

        if self.history:

            points = list(self.history)

            x = [
                p[0]
                for p in points
            ]

            for j, ax in enumerate(self.axes):

                y = [
                    p[j + 1]
                    for p in points
                ]

                self.lines[j].set_data(x, y)

                margin = max(
                    1,
                    (max(y) - min(y)) * 0.12
                )

                ax.set_ylim(
                    min(y) - margin,
                    max(y) + margin
                )

                ax.set_xlim(
                    max(0, x[-1] - WINDOW_SECONDS),
                    max(WINDOW_SECONDS, x[-1] + 0.01)
                )

        self.status.set_text(
            f"{self.index:,}/{len(self.samples):,} samples "
            f"({self.index / FS:.1f}/"
            f"{len(self.samples) / FS:.1f} s)"
        )

        # ==================================
        # FINISH PLAYBACK
        # ==================================

        if self.index == len(self.samples):

            self.done = True

            self.animation.event_source.stop()

            self.status.set_text(
                "COMPLETE - all recorded samples replayed"
            )

        return self.lines

    # ======================================
    # RUN
    # ======================================

    def run(self):

        self.animation = FuncAnimation(
            self.fig,
            self.update,
            interval=50,
            cache_frame_data=False
        )

        plt.show()


# ==========================================
# MAIN
# ==========================================

def main():

    path = choose_recording()

    if path is None:
        return

    print(
        f"\nReplaying {path.name} "
        f"at {FS} samples/second..."
    )

    VirtualSensor(path).run()


if __name__ == "__main__":

    try:
        main()

    except (ValueError, OSError) as error:
        print("Error:", error)