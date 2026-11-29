
open_project {C:/Users/austi/EC601FinalProj/EC601FinalProj.xpr}

set_property top tb_ppg_filter_uart [get_filesets sim_1]

update_compile_order -fileset sim_1

launch_simulation -simset sim_1 -mode behavioral

run all

catch {close_sim}

catch {close_project}

exit
