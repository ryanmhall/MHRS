"""
EC551 - Fully Automatic PPG Demonstration

One command:
    py ppg_auto_demo.py

Workflow:
1. Choose one of four PPG recordings
2. Generate RED and IR memory files
3. Launch Vivado simulation automatically
4. Process samples through Verilog Butterworth
5. Transmit samples through simulated Verilog UART
6. Read decoded UART packets automatically
7. Calculate BPM in Python
8. Display the live dashboard at 100 Hz

No physical FPGA required for this demonstration.
"""

import csv
import queue
import re
import subprocess
import threading
import time

from pathlib import Path

import matplotlib.pyplot as plt
from matplotlib.animation import FuncAnimation

from ppg_monitor_dashboard import (
    FS,
    Dashboard,
    PeakBpmModel,
    parse_monitor_frame
)


# ==========================================
# 1. FILE LOCATIONS
# ==========================================

ROOT = Path(__file__).resolve().parent

DATA_DIR = ROOT / "PPGSamplesMAX"

VIVADO = Path(
    r"C:\AMDDesignTools\2026.1\Vivado\bin\vivado.bat"
)

PROJECT = Path(
    r"C:\Users\austi\EC601FinalProj\EC601FinalProj.xpr"
)

INPUT_DIR = PROJECT.parent / "ppg_demo_input"

SIM_DIR = (
    PROJECT.parent
    / "EC601FinalProj.sim"
    / "sim_1"
    / "behav"
    / "xsim"
)

UART_FILE = SIM_DIR / "uart_monitor_frames.txt"

TCL_FILE = ROOT / "run_ppg_automatic.tcl"

LOG_FILE = ROOT / "vivado_auto_demo.log"


# ==========================================
# 2. CHOOSE A RECORDING
# ==========================================

def choose_recording():

    if not DATA_DIR.is_dir():
        raise FileNotFoundError(
            f"Missing PPGSamplesMAX folder: {DATA_DIR}"
        )

    files = sorted(
        path
        for path in DATA_DIR.glob("ppg_*.csv")
        if "copy" not in path.stem.lower()
    )

    if not files:
        raise FileNotFoundError(
            "No recordings found in PPGSamplesMAX."
        )

    print("\n====================================")
    print("    EC551 AUTOMATIC PPG MONITOR")
    print("====================================")

    print("\nAvailable recordings:\n")

    for number, path in enumerate(files, start=1):
        print(f"{number}. {path.name}")

    print("\n0. Exit")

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

        print("Please enter a valid recording number.")


# ==========================================
# 3. PREPARE VERILOG MEMORY FILES
# ==========================================

def prepare_recording(path):

    red_samples = []
    ir_samples = []

    # Read original CSV recording
    with path.open(
        "r",
        newline="",
        encoding="utf-8-sig"
    ) as source:

        reader = csv.DictReader(source)

        if not {"red", "ir"}.issubset(
            reader.fieldnames or []
        ):
            raise ValueError(
                "CSV must contain red and ir columns."
            )

        for line_number, row in enumerate(
            reader,
            start=2
        ):

            try:
                red = int(row["red"])
                ir = int(row["ir"])

            except (ValueError, TypeError):
                raise ValueError(
                    f"Invalid sample at CSV line {line_number}"
                )

            # MAX30102 provides 18-bit data
            if not (
                0 <= red < (1 << 18)
                and 0 <= ir < (1 << 18)
            ):
                raise ValueError(
                    f"Invalid 18-bit value at line {line_number}"
                )

            red_samples.append(red)
            ir_samples.append(ir)

    sample_count = len(ir_samples)

    if not 0 < sample_count <= 20000:
        raise ValueError(
            "The current testbench supports "
            "1 to 20,000 samples."
        )

    # Create the Vivado input folder
    INPUT_DIR.mkdir(
        parents=True,
        exist_ok=True
    )

    # Generate RED memory
    red_file = INPUT_DIR / "selected_red.mem"

    red_file.write_text(
        "".join(
            f"{value:05X}\n"
            for value in red_samples
        ),
        encoding="ascii"
    )

    # Generate IR memory
    ir_file = INPUT_DIR / "selected_ir.mem"

    ir_file.write_text(
        "".join(
            f"{value:05X}\n"
            for value in ir_samples
        ),
        encoding="ascii"
    )

    # Generate sample count
    count_file = INPUT_DIR / "selected_count.txt"

    count_file.write_text(
        f"{sample_count}\n",
        encoding="ascii"
    )

    print("\n====================================")
    print("RECORDING PREPARED")
    print("====================================")

    print("Recording:", path.name)
    print("Samples:", sample_count)

    print(
        "Duration:",
        f"{sample_count / FS:.2f} seconds"
    )

    print("\nGenerated:")
    print("selected_red.mem")
    print("selected_ir.mem")
    print("selected_count.txt")

    return sample_count


# ==========================================
# 4. CREATE VIVADO AUTOMATION SCRIPT
# ==========================================

def create_tcl_script():

    commands = f"""
open_project {{{PROJECT.as_posix()}}}

set_property top tb_ppg_filter_uart [get_filesets sim_1]

update_compile_order -fileset sim_1

launch_simulation -simset sim_1 -mode behavioral

run all

catch {{close_sim}}

catch {{close_project}}

exit
"""

    TCL_FILE.write_text(
        commands,
        encoding="utf-8"
    )


# ==========================================
# 5. RUN VIVADO AUTOMATICALLY
# ==========================================

def run_vivado(
    expected_count,
    simulation_done,
    errors
):

    try:

        print("\nStarting Vivado simulation...")

        with LOG_FILE.open(
            "w",
            encoding="utf-8"
        ) as log:

            result = subprocess.run(
                [
                    str(VIVADO),
                    "-mode", "batch",
                    "-source", str(TCL_FILE)
                ],
                cwd=PROJECT.parent,
                stdout=log,
                stderr=subprocess.STDOUT
            )

        log_text = LOG_FILE.read_text(
            encoding="utf-8",
            errors="replace"
        )

        # Check actual simulation results
        sent_match = re.search(
            r"Samples sent:\s*(\d+)",
            log_text
        )

        received_match = re.search(
            r"UART frames received:\s*(\d+)",
            log_text
        )

        sent = (
            int(sent_match.group(1))
            if sent_match
            else -1
        )

        received = (
            int(received_match.group(1))
            if received_match
            else -1
        )

        passed = (
            "PASS: ALL UART FRAMES RECEIVED"
            in log_text
        )

        if (
            result.returncode != 0
            or not passed
            or sent != expected_count
            or received != expected_count
        ):

            errors.append(
                "Vivado simulation did not pass. "
                "Check vivado_auto_demo.log."
            )

            print("Vivado simulation FAILED.")

        else:

            print(
                f"Vivado PASS: "
                f"{received:,}/{expected_count:,} "
                f"UART packets received."
            )

    except Exception as error:

        errors.append(
            "Vivado error: " + str(error)
        )

    finally:

        simulation_done.set()


# ==========================================
# 6. AUTOMATICALLY READ UART OUTPUT
# ==========================================

def read_uart_output(
    packets,
    simulation_done,
    reader_done,
    errors
):

    try:

        # Wait until Vivado creates the output
        while not UART_FILE.exists():

            if simulation_done.is_set():
                return

            time.sleep(0.05)

        # Read packets as XSim writes them
        with UART_FILE.open("rb") as file:

            while True:

                position = file.tell()

                line = file.readline()

                # Only process complete packets
                if line.endswith(b"\n"):

                    frame = parse_monitor_frame(
                        line
                    )

                    if frame is not None:

                        packets.put(frame)

                    elif line.strip():

                        errors.append(
                            "An invalid UART packet was found."
                        )

                else:

                    # Wait for the rest of the line
                    file.seek(position)

                    if simulation_done.is_set():
                        break

                    time.sleep(0.02)

    except Exception as error:

        errors.append(
            "UART reader error: " + str(error)
        )

    finally:

        reader_done.set()


# ==========================================
# 7. LIVE DASHBOARD
# ==========================================

def start_dashboard(
    recording_name,
    expected_count,
    packets,
    simulation_done,
    reader_done,
    errors
):

    # BPM is still calculated in Python
    bpm_detector = PeakBpmModel()

    # Reuse our existing four-graph dashboard
    dash = Dashboard(
        "VERILOG SIMULATION: "
        + recording_name
        + " | Filter: Verilog | BPM: Python"
    )

    displayed = 0
    playback_start = None
    finished = False

    # ======================================
    # UPDATE GRAPHS
    # ======================================

    def update(_):

        nonlocal displayed
        nonlocal playback_start
        nonlocal finished

        if finished:
            return dash.refresh_plot()

        # Start playback once packets arrive
        if (
            playback_start is None
            and not packets.empty()
        ):

            playback_start = time.perf_counter()

            print(
                "Receiving Verilog UART packets..."
            )

        # ==================================
        # REAL-TIME 100 HZ PLAYBACK
        # ==================================

        if playback_start is not None:

            elapsed = (
                time.perf_counter()
                - playback_start
            )

            due = min(
                expected_count,
                int(elapsed * FS) + 1
            )

            while displayed < due:

                try:

                    frame = packets.get_nowait()

                except queue.Empty:
                    break

                (
                    sequence,
                    red,
                    ir,
                    filtered_ir,
                    fpga_bpm,
                    fpga_valid
                ) = frame

                # IMPORTANT:
                # filtered_ir came from VERILOG.
                # Do not run the Python filter again.

                bpm, valid = bpm_detector.push(
                    filtered_ir
                )

                # Update dashboard
                dash.add(
                    red,
                    ir,
                    filtered_ir,
                    bpm,
                    valid
                )

                displayed += 1

        # ==================================
        # SIMULATION COMPLETED
        # ==================================

        if (
            simulation_done.is_set()
            and reader_done.is_set()
            and packets.empty()
        ):

            finished = True

            if (
                errors
                or displayed != expected_count
            ):

                dash.subtitle.set_text(
                    "Simulation incomplete - check log"
                )

                print("\nSimulation issues:")

                for error in errors:
                    print("-", error)

                if displayed != expected_count:
                    print(
                        f"Displayed {displayed:,} "
                        f"of {expected_count:,} samples."
                    )

            else:

                dash.subtitle.set_text(
                    f"COMPLETE: {displayed:,} "
                    f"Verilog-filtered samples | "
                    f"{recording_name}"
                )

                print(
                    f"\nCOMPLETE: {displayed:,} "
                    "samples displayed."
                )

            animation.event_source.stop()

        return dash.refresh_plot()

    # ======================================
    # START ANIMATED DASHBOARD
    # ======================================

    animation = FuncAnimation(
        dash.fig,
        update,
        interval=50,
        cache_frame_data=False
    )

    plt.show()


# ==========================================
# 8. MAIN PROGRAM
# ==========================================

def main():

    # Check Vivado installation
    if not VIVADO.is_file():

        raise FileNotFoundError(
            f"Vivado not found: {VIVADO}"
        )

    # Check existing Vivado project
    if not PROJECT.is_file():

        raise FileNotFoundError(
            f"Project not found: {PROJECT}"
        )

    # ======================================
    # STEP 1: SELECT RECORDING
    # ======================================

    recording = choose_recording()

    if recording is None:
        return

    # ======================================
    # STEP 2: PREPARE MEMORY FILES
    # ======================================

    expected_count = prepare_recording(
        recording
    )

    # ======================================
    # STEP 3: PREPARE VIVADO SCRIPT
    # ======================================

    create_tcl_script()

    # ======================================
    # STEP 4: REMOVE OLD UART OUTPUT
    # ======================================

    # Prevent accidentally reading packets
    # left over from an earlier simulation.

    if UART_FILE.exists():

        try:
            UART_FILE.unlink()

        except PermissionError:

            raise RuntimeError(
                "UART file is locked. "
                "Close Vivado/XSim and retry."
            )

    # ======================================
    # STEP 5: START BACKGROUND WORKERS
    # ======================================

    packets = queue.Queue()

    simulation_done = threading.Event()
    reader_done = threading.Event()

    errors = []

    reader_thread = threading.Thread(
        target=read_uart_output,
        args=(
            packets,
            simulation_done,
            reader_done,
            errors
        ),
        daemon=True
    )

    simulation_thread = threading.Thread(
        target=run_vivado,
        args=(
            expected_count,
            simulation_done,
            errors
        ),
        daemon=True
    )

    reader_thread.start()
    simulation_thread.start()

    # ======================================
    # STEP 6: OPEN DASHBOARD
    # ======================================

    start_dashboard(
        recording.stem,
        expected_count,
        packets,
        simulation_done,
        reader_done,
        errors
    )


# ==========================================
# 9. RUN
# ==========================================

if __name__ == "__main__":

    try:
        main()

    except (
        OSError,
        ValueError,
        RuntimeError
    ) as error:

        print("ERROR:", error)