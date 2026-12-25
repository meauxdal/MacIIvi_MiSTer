# Fitter-only setup margin on the tightest HDMI scaler paths. Sign-off still
# checks the real PLL period.
if {$::quartus(nameofexecutable) eq "quartus_fit"} {
    set hdmi_out_clk [get_clocks -nowarn {pll_hdmi|pll_hdmi_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk}]
    if {[get_collection_size $hdmi_out_clk] == 1} {
        set hdmi_target [expr {[get_clock_info -period $hdmi_out_clk] - 0.300}]
        # line end wraps the horizontal counter and enables the vertical
        # ones, frame end wraps those, horizontal accumulator feeds the
        # interpolation direction, polyphase sums leave the DSPs to be added
        # and clamped
        foreach {hdmi_src hdmi_dst} {
            {ascal:ascal|o_hcpt[*]}
            {ascal:ascal|o_hcpt[*] ascal:ascal|o_vcpt_pre3[*] ascal:ascal|o_vcpt_pre2[*] ascal:ascal|o_vcpt_pre[*] ascal:ascal|o_vcpt[*]}
            {ascal:ascal|o_vcpt_pre3[*]}
            {ascal:ascal|o_vcpt_pre3[*] ascal:ascal|o_sync ascal:ascal|o_bibu}
            {ascal:ascal|o_hacc[*]}
            {ascal:ascal|o_dir[*]}
            {ascal:ascal|o_h_poly_t.*}
            {ascal:ascal|o_h_poly_pix.*}
            {ascal:ascal|o_v_poly_t.*}
            {ascal:ascal|o_v_poly_pix.*}
        } {
            set_max_delay -from [get_registers $hdmi_src] -to [get_registers $hdmi_dst] $hdmi_target
        }
        post_message "HDMI scaler fitter target $hdmi_target ns"
    } else {
        post_message -type warning "HDMI output clock not found, no scaler fitter margin"
    }
}
