# Independent pixel PLL. The card crosses domains via synchronizers and dual-clock RAM.
set_clock_groups -asynchronous -group [get_clocks {emu|jmfb_pll|*|divclk}]
