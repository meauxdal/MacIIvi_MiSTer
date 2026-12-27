# 100 MHz video clock. The card crosses domains via synchronizers and dual-clock RAM.
set_clock_groups -asynchronous -group [get_clocks {emu|pll|pll_inst|altera_pll_i|general[3].*|divclk}]
