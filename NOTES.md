# Notes: AirDrop (`owly` v0.5.0) on Qualcomm WCN7850 (`ath12k_wifi7_pci`, Kernel 7.3.8)

## Hardware & OS Verified
- **Device:** Qualcomm Technologies, Inc NCM8x5/WCN785x Wi-Fi 7 (`17cb:1107`, Subsystem `105b:e0f7`, `wcn7850 hw2.0`)
- **Driver:** `ath12k_wifi7_pci` (`ath12k_wifi7`, `ath12k`)
- **Kernel:** `7.3.8-300.fc45.x86_64` (Fedora Linux 45, Secure Boot disabled, `kernel-devel-7.3.8` installed)
- **Firmware:** `WLAN.HMT.1.1.c7-00108-QCAHMTSWPL_V1.0_V2.0_SILICONZ_UPSTREAM-3`
- **Regulatory Domain (`DE`):** Channels 6 (`2437 MHz`), 44 (`5220 MHz`), and 149 (`5745 MHz`) are all permitted without `No-IR` or `DFS`.
- **Supported modes (`iw list`):** `managed`, `AP`, `monitor` (software interface mode), `P2P-client`, `P2P-GO`, `P2P-device`. No `IBSS`, no `active monitor`, no `NAN`.

## Why Stock `owly` Blocks `ath12k_wifi7_pci` by Default
In `owly/crates/owly-radio/drivers.toml`:
- `[drivers.ath12k_wifi7_pci]` is marked `status = "broken"` and `mode = "shared"` (referencing [t4t5/owly#40](https://github.com/t4t5/owly/issues/40), where shared mode heard nothing from the iPhone, while exclusive mode via hidden AP/`hostapd` was untested — and user `@mal-cap` later reported success on `17cb:1107` / kernel 7.3.0 in exclusive mode after `ath12k` patches).
- `./config/radio.toml` (`allow_untested = true`, `country = "DE"`, `channels = [6, 44, 149]`) and `./config/drivers.toml` (`status = "untested"`, `mode = "exclusive"`) override this for testing.

## Out-of-Tree `ath12k` Build Status
- Exact `v7.3.8` source (`drivers/net/wireless/ath/ath12k`) cloned into `ath12k-src-tree/` and copied to `ath12k-build/`.
- Out-of-tree compilation against `/lib/modules/7.3.8-300.fc45.x86_64/build` succeeds cleanly and produces `ath12k.ko` and `wifi7/ath12k_wifi7.ko` with matching `vermagic: 7.3.8-300.fc45.x86_64 SMP preempt mod_unload`.

## Key Code Observations in `ath12k` (`v7.3.8`) for Follow-up Patching if Stock Fails
1. **`ath12k-build/wifi7/hw.c` (line 477, 488):** WCN7850 sets `.rxdma1_enable = false`, `.supports_monitor = true`, and `.interface_modes` does not include `NL80211_IFTYPE_MONITOR` directly (it is added via `ath12k_mac_setup_iface_combinations` / `mac.c` when `supports_monitor = true`).
2. **`ath12k-build/mac.c` (line 14901):** `ieee80211_hw_set(hw, NO_VIRTUAL_MONITOR);` is set.
3. **`ath12k-build/wifi7/hw.c` (lines 932–935):** `ath12k_wifi7_mac_op_tx` explicitly drops any frame whose `vif` is `WMI_VDEV_TYPE_MONITOR`:
   ```c
   if (ahvif->vdev_type == WMI_VDEV_TYPE_MONITOR) {
       ieee80211_free_txskb(hw, skb);
       return;
   }
   ```
   Therefore, injected frames only reach the radio if `mac80211` maps `info->control.vif` to the co-located `STA`/`AP` vif (same MAC address on the same channel), NOT if they arrive on the monitor vif itself.
4. **`ath12k-build/wifi7/dp_tx.c` (lines 288–293):** `HAL_TCL_ENCAP_TYPE_RAW` is rejected with `-EINVAL` unless `ATH12K_FLAG_RAW_MODE` is set.
5. **`ath12k-build/wifi7/dp_mon.c` (lines 3195–3233, 3407–3419):** Because WCN7850 has `rxdma1_enable = false`, monitor RX uses `__ath12k_wifi7_dp_mon_process_ring`, which depends on `ar->monitor_started` and `pmon->mon_ppdu_status == DP_PPDU_STATUS_START` and reads `dp->rxdma_err_dst_ring[mac_id]` when `hal_status == HAL_TLV_STATUS_PPDU_DONE`.

## Discovery After `02-test-monitor-rx.sh` (Why Stock Monitor Had 0 RX Frames)
- Running `02-test-monitor-rx.sh` captured 50 packets, **all** of which were TX loopback echoes (`SA:a6:d2:5e:ed:8f:ad`, radiotap `[bit 15]` TX flags) and **0** real over-the-air RX frames.
- **Root cause verified in `ath12k` + `mac80211` + `owly`:**
  1. `ath12k` sets `IEEE80211_HW_NO_VIRTUAL_MONITOR` (`ath12k-build/mac.c:14901`) and defers `monitor_vdev` creation / `ath12k_mac_monitor_start()` until `ath12k_mac_op_assign_vif_chanctx()` (`ath12k-build/mac.c:10916,12364`).
  2. In `mac80211` (`net/mac80211/cfg.c:1064`), bringing up a monitor interface on a `NO_VIRTUAL_MONITOR` driver does **not** assign a `chanctx` until `NL80211_CMD_SET_WIPHY` (`iw dev owlymon0 set freq ...`) is executed.
  3. Neither `02-test-monitor-rx.sh` nor `owly` (in `shared` or `exclusive` modes; `owly` only calls `set_freq(MONITOR, ...)` in `active_monitor()` at `owly/crates/owly-radio/src/injection/setup.rs:587`) tunes `owlymon0`. Therefore `ar->monitor_started` remains `false` and WCN7850 delivers 0 RX frames.
- **TX injection detail for follow-up:**
  - `mac80211` (`net/mac80211/tx.c:2425-2434`) remaps injected frames whose `hdr->addr2` matches a running `STA` or `AP` vif onto that vif (bypassing `ath12k_wifi7_mac_op_tx`'s `WMI_VDEV_TYPE_MONITOR` drop at `wifi7/hw.c:932`).
  - However, injected Data frames on an `IEEE80211_OFFLOAD_ENCAP_ENABLED` vif may still need an `ath12k` patch in `ath12k-build/wifi7/dp_tx.c:255-286` (`is_diff_encap` / `IEEE80211_TX_CTL_INJECTED`) if AWDL Action frames sync but Data/TCP fails.

## Patch Applied (`ath12k-wcn7850-airdrop.patch`)
1. **Why `03-test-monitor-tuned.sh` failed with `-16 (EBUSY)`:**
   - `cfg80211_set_monitor_channel` (`net/wireless/chan.c:1820`) returns `-EBUSY` whenever `cfg80211_has_monitors_only(rdev)` is false (i.e. whenever any STA/AP/P2P-GO interface is active).
   - Because `ath12k` sets `IEEE80211_HW_NO_VIRTUAL_MONITOR` and only starts `monitor_vdev` in `ath12k_mac_op_assign_vif_chanctx()`, any co-located monitor interface never receives a `chanctx` and `ath12k_mac_monitor_start()` never runs.
2. **Patch in `ath12k-build/mac.c`:**
   - `ath12k_mac_get_any_chanctx_conf_iter()`: when multiple chanctxs exist on `ar` (e.g. `concurrent` mode with STA on ch 100 + `owlygo0` on ch 6/44/149), prefer an AWDL social channel (`2437`, `5220`, or `5745` MHz).
   - `ath12k_mac_op_add_interface()`: for a co-located `NL80211_IFTYPE_MONITOR` on single-radio `ah->num_radio == 1`, if an active chanctx already exists, create the monitor vdev and call `ath12k_mac_monitor_start(ar)` immediately (with clean rollback on error).
   - `ath12k_mac_op_remove_interface()` and `ath12k_mac_op_assign_vif_chanctx()`: cleanly stop `ath12k_mac_monitor_stop(ar)` if `arvif->is_started` was set by the co-located path.
3. **Patch in `ath12k-build/wifi7/hw.c` (Injected TX via WMI):**
   - `owly browse` discovered both Apple devices' mDNS/AirDrop service IDs (`rx_data 114, delivered 76`), proving RX works, while `/Discover` TCP SYNs sent via `ath12k_wifi7_dp_tx` (TCL data ring on `owlyap0`) timed out.
   - Reverted `wifi7/dp_tx.c` to clean upstream and instead routed `(info_flags & IEEE80211_TX_CTL_INJECTED)` in `ath12k_wifi7_mac_op_tx()` (`wifi7/hw.c:982`) through `ath12k_mac_mgmt_tx()` (`WMI_MGMT_TX_SEND_CMDID`), which already sends injected AWDL frames cleanly without AST lookup or TCL ring issues.
4. **Patch in `ath12k-build/dp_htt.c` (Monitor-Teardown-Fix):**
   - On WCN7850 (`rxdma1_enable == false`), `ath12k_dp_tx_htt_rx_monitor_mode_ring_config(ar, false)` reconfigures `dp->rx_mac_buf_ring[i]` (`HAL_RXDMA_BUF`) with monitor-mode TLV filters, but on `reset == true` upstream skipped restoring `rxdma_ring_sel_config(ab)` AND sent `ath12k_mac_mon_status_filter_default` (`rxmon_disable = false`, `EN_RXMON = 1`) to `HAL_RXDMA_MONITOR_STATUS`.
   - Because `ar->monitor_started` was cleared, `wifi7/dp_mon.c` stopped reaping `rx_mon_status_refill_ring` while firmware kept filling it (`EN_RXMON = 1`), exhausting WCN7850 RXDMA buffers ~30s later and causing all `send auth` attempts to time out until module reload/reboot.
   - Fix: on `reset == true`, restore `ab->hw_params->hw_ops->rxdma_ring_sel_config(ab)` AND zero `tlv_filter` with `tlv_filter.rxmon_disable = true` (`EN_RXMON = 0`) for `HAL_RXDMA_MONITOR_STATUS`.
5. **Keeping Wi-Fi connected (`concurrent` vs `shared`):**
   - WCN7850 reports `#channels <= 2` and `P2P-GO` support (`iw list`), so `owly` `concurrent` mode (`config/drivers-concurrent.toml`, `06-switch-mode.sh concurrent`) can keep `wlp195s0` connected on ch 100 while running `owlygo0` on an AWDL social channel (e.g. ch 6 or 44).
   - Alternatively, `shared` mode (`config/drivers-shared.toml`) keeps Wi-Fi connected without a second channel if the router/AP itself is on channel 6, 44, or 149.


