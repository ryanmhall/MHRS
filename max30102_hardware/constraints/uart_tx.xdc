# Add this ONE constraint alongside the existing ID/raw-test XDC.
# FPGA D4 -> onboard FTDI UART receiver -> existing PROG/UART USB cable.
set_property -dict { PACKAGE_PIN D4 IOSTANDARD LVCMOS33 } [get_ports {uart_tx}]
