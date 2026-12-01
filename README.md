# MHRS — Multispectral Heart-Rate Sensor

**Boston University | EC601 | Fall 2026**  
**Team Members:** Aoke Huang and Ryan Hall

## Project Overview

The Multispectral Heart-Rate Sensor (MHRS) project investigates wearable photoplethysmography (PPG), an optical sensing technique that measures pulse-related changes in blood volume using reflected light.

Our original objective was to develop a multispectral optical sensing platform to investigate how LED wavelength, photodiode placement, and signal processing influence heart-rate measurement reliability during movement.

Throughout the project, we designed and fabricated custom optical sensor PCBs, assembled the electronic components, and developed a wearable housing using SolidWorks.

Due to limited access to laboratory equipment, we were unable to complete end-to-end signal acquisition using our custom PCB. We therefore expanded the software portion of the project by implementing a **Verilog Butterworth filter, UART communication, and a Python heart-rate monitoring dashboard**.

Our final demonstration combines the completed hardware designs with a working Verilog/Python processing pipeline using previously recorded MAX30102 PPG signals.

---

## 1. Hardware Development

### Custom Optical PCB

We designed a compact multispectral optical sensor PCB in KiCad.

The PCB contains:

- **Six LEDs:** two green (525 nm), two yellow (590 nm), and two infrared (940 nm).
- **Three photodiodes:** two skin-facing photodiodes and one rear reference photodiode.
- Two capacitors.
- A 12-pin connector for interfacing with external electronics.

The purpose of this design was to investigate different optical configurations and determine how wavelength and LED-photodiode positioning affect PPG signal quality.

### Wearable Housing

We developed a custom enclosure in SolidWorks to accommodate the PCB and its electronic components.

The housing design considered:

- PCB dimensions and mounting-hole alignment.
- Clearance for the 12-pin connector.
- Space for components protruding from the PCB.
- Optical openings for the LEDs and photodiodes.
- Manufacturing tolerances for 3D printing.

The enclosure was designed and 3D-printed as part of the hardware prototyping process.

### Hardware Testing and Limitations

We successfully assembled three optical sensor PCBs and performed individual component checks using a multimeter.

However, we were unable to complete full system testing because we did not obtain the necessary laboratory access and equipment within the project timeline.

| Hardware Task | Status |
|---|---|
| PCB schematic and layout | Completed |
| PCB fabrication | Completed |
| Component soldering and assembly | Completed |
| Individual LED and photodiode checks | Completed |
| SolidWorks housing design | Completed |
| Housing 3D printing | Completed |
| Benchtop system architecture and wiring | Prepared |
| End-to-end PPG acquisition from custom PCB | Not verified |
| Heart-rate accuracy testing using custom PCB | Not completed |

Although individual components were checked, these tests do not establish the accuracy or overall performance of the completed optical sensor.

---

## 2. Software Development — Verilog and Python

To continue developing the signal-processing system without depending on laboratory equipment, we implemented a simulation-based PPG processing pipeline.

The software uses four real PPG recordings previously collected with the MAX30102 sensor.

### System Architecture

```text
          Four Recorded PPG Datasets
              (Raw RED and IR)
                       |
                       v
              Python Launcher
             ppg_auto_demo.py
                       |
                       v
            Generate Memory Files
                (.mem files)
                       |
                       v
               Vivado Simulation
                       |
                       v
             Verilog Butterworth
                Bandpass Filter
                   0.5–4 Hz
                       |
                       v
             Verilog UART Module
                       |
                       v
              UART Simulation
                   Output
                       |
                       v
              Python Dashboard
                       |
             +---------+---------+
             |                   |
             v                   v
       Signal Graphs        BPM Calculation
                          (Autocorrelation)
```

The filtering and UART stages are implemented in Verilog and executed through Vivado simulation. Python handles data loading, automation, BPM estimation, and visualization.

**Important:** This demonstration uses actual Verilog-filtered output from simulation. Python does not replace the main Verilog Butterworth filter.

---

## 3. Recorded PPG Datasets

Four recordings were collected using the MAX30102 PPG sensor.

| Recording | Number of Samples |
|---|---:|
| Ian — Left Thumb | 11,094 |
| Ian — Right Thumb | 10,486 |
| Sirena — Left Thumb | 11,293 |
| Sirena — Right Thumb | 12,337 |

The recordings contain raw red and infrared optical measurements and are processed at approximately 100 Hz.

The recorded data is stored in:

`PPGSamplesMAX/`

These measurements allow us to evaluate our signal-processing implementation without requiring live sensor acquisition during the demonstration.

---

## 4. Verilog Butterworth Bandpass Filter

We implemented a digital Butterworth bandpass filter in Verilog to process the raw infrared PPG signal.

### Filter Specifications

| Parameter | Value |
|---|---|
| Filter type | Butterworth bandpass |
| Passband | 0.5–4 Hz |
| Sampling frequency | 100 Hz |
| Implementation | Fixed-point Verilog |
| Filter structure | Four second-order sections |
| Coefficient format | Q28 |
| Output | Signed 24-bit filtered samples |

The filter removes slow baseline variations and attenuates high-frequency components outside the selected passband.

Unlike offline zero-phase filtering, our Verilog implementation processes incoming samples causally and is suitable for an eventual real-time FPGA implementation.

### Filter Verification

To verify the numerical implementation, we compared the Verilog filter against a Python fixed-point reference.

**Result: All 3,000 comparison samples matched exactly.**

This demonstrates numerical agreement between the tested Verilog implementation and Python reference. It does not independently establish improved PPG signal quality or heart-rate accuracy.

**Relevant file:** `max30102_hardware/rtl/ppg_butterworth_bp.v`

---

## 5. Verilog UART Communication

We implemented UART transmission logic to output raw and filtered PPG measurements.

The UART packets follow this format:

```text
M,ssss,rrrrr,iiiii,ffffff,bb,v
```

The packet includes:

- Sample sequence number.
- Raw RED PPG measurement.
- Raw IR PPG measurement.
- Filtered IR measurement.
- Reserved BPM and BPM-validity fields.

The BPM fields are currently placeholders because BPM is calculated in Python.

**Relevant file:** `max30102_hardware/rtl/ppg_monitor_uart.v`

---

## 6. Full-Recording Verilog Simulation

We created a Vivado testbench that reads recorded MAX30102 samples from memory files and processes them through the Verilog filter and UART transmitter.

The testbench verifies that the system can process an entire recording and produce the expected UART frames.

### Simulation Results

| Test | Result |
|---|---:|
| Samples transmitted | 10,486 |
| UART frames received | 10,486 |
| UART bytes received | 325,066 |
| Result | PASS — All UART Frames Received |

The full-recording simulation successfully transmitted and received all 10,486 UART frames.

These results verify the tested simulation pipeline, not operation on the physical FPGA.

**Relevant file:** `max30102_hardware/sim/tb_ppg_filter_uart.v`

---

## 7. Python Heart-Rate Dashboard

We developed a Python dashboard to visualize the processed PPG signals and calculate heart rate.

The dashboard displays:

- Raw RED PPG signal.
- Raw infrared PPG signal.
- Verilog-filtered infrared PPG signal.
- Estimated heart rate in beats per minute (BPM).

Heart rate is estimated using autocorrelation and signal-quality checks.

The dashboard uses the actual filtered values produced by the Verilog simulation.

**Relevant file:** `ppg_monitor_dashboard.py`

### BPM Estimation

The BPM estimation process uses the repeating patterns in the filtered PPG waveform to estimate pulse frequency.

The estimated heart rate is calculated from the detected pulse period:

\[
\text{BPM}=\frac{60}{T_{\text{pulse}}}
\]

where \(T_{\text{pulse}}\) is the estimated time between consecutive heartbeats in seconds.

Because our four recordings do not include synchronized ECG reference measurements, these BPM estimates have not been independently validated for accuracy.

---

## 8. Automated One-Command Demonstration

We integrated the Verilog simulation and Python processing workflow into an automated launcher.

**Main file:** `ppg_auto_demo.py`

The launcher performs the following steps:

1. Allows the user to select one of four PPG recordings.
2. Generates Verilog memory files from the selected recording.
3. Launches Vivado simulation.
4. Processes the recording using the Verilog Butterworth filter.
5. Collects UART output generated during simulation.
6. Opens the Python dashboard to visualize the results and estimate BPM.

### Requirements

- Windows
- Python 3
- AMD Vivado / XSim (tested with Vivado 2026.1)
- NumPy
- SciPy
- Pandas
- Matplotlib

Install the Python dependencies:

```bash
py -m pip install numpy scipy pandas matplotlib
```

### Run the Demonstration

From the project directory:

```bash
py ppg_auto_demo.py
```

Select one of the available recordings when prompted.

**Note:** The current launcher uses local Windows paths for Vivado and the project directory. These must be updated if the project is moved to another computer.

The Verilog testbench also contains absolute paths for generated memory files. A compatible Vivado project must be configured locally before running the demonstration.

Avoid running multiple Vivado simulations simultaneously because they may conflict over simulation log and output files.

---

## 9. Important Project Files

| File or Directory | Description |
|---|---|
| `ppg_auto_demo.py` | Automated Python launcher |
| `ppg_monitor_dashboard.py` | Heart-rate dashboard and BPM estimation |
| `virtual_ppg_sensor.py` | Recording utilities and Python filter reference |
| `PPGSamplesMAX/` | Four recorded MAX30102 PPG datasets |
| `max30102_hardware/rtl/ppg_butterworth_bp.v` | Verilog Butterworth filter |
| `max30102_hardware/rtl/ppg_monitor_uart.v` | Verilog UART transmitter |
| `max30102_hardware/sim/tb_ppg_filter_uart.v` | Full-recording simulation testbench |
| `max30102_hardware/rtl/max30102_filtered_top.v` | Integrated sensor/filter/UART RTL |
| `max30102_hardware/rtl/max30102_stream_top.v` | MAX30102 sensor-interface RTL |
| `max30102_hardware/constraints/` | FPGA constraint files |
| `oldfiles/` | Earlier PPG analysis files and documentation |

---

## 10. Previous PPG-DaLiA Analysis

Earlier in the project, we investigated heart-rate estimation using the publicly available PPG-DaLiA dataset.

This analysis included:

- Loading wrist-based PPG measurements.
- Butterworth bandpass filtering.
- Window-based frequency-domain heart-rate estimation.
- Median-based outlier rejection and smoothing.
- Comparison against ECG-derived reference heart rates.

The earlier Python analysis is preserved in `oldfiles/`.

This work served as an initial software baseline before we developed the Verilog-based processing demonstration.

**Dataset:** [PPG-DaLiA — UCI Machine Learning Repository](https://archive.ics.uci.edu/dataset/495/ppg+dalia)

---

## 11. Project Limitations

Our final project has several important limitations:

- The custom PCB was fabricated and individual components were tested, but complete PPG signal acquisition from the assembled optical system was not demonstrated.
- We were unable to perform full benchtop validation because laboratory equipment and access were unavailable.
- The demonstrated Verilog filtering and UART communication run in Vivado simulation rather than through a live physical FPGA-to-computer connection.
- The recorded MAX30102 datasets do not include synchronized ECG ground truth, limiting quantitative evaluation of heart-rate accuracy.
- Comparisons between different LED wavelengths and photodiode configurations remain future research directions.

---

## 12. Future Work

Future improvements could include:

- Completing electrical integration of the custom PCB with the ADPD4100 analog front end.
- Acquiring raw PPG measurements directly from the fabricated sensor.
- Comparing green, yellow, and infrared measurements.
- Evaluating different LED-photodiode configurations.
- Testing the sensor under stationary and moving conditions.
- Running the Verilog pipeline on a physical FPGA with live sensor input.
- Comparing estimated heart rate with synchronized reference measurements.

---

## Conclusion

The MHRS project combined hardware prototyping with digital signal-processing development.

We successfully designed and fabricated a custom multispectral optical sensor, assembled its components, and developed a wearable housing.

Although complete hardware signal acquisition was not achieved, we demonstrated a functional simulation-based processing pipeline using **Verilog Butterworth filtering, UART communication, and Python BPM estimation**.

The project establishes a foundation for future experiments involving wearable optical sensors and FPGA-based heart-rate signal processing.
