/* appended by inject-port overlay: monitor-netdev tx inject helpers */
#ifdef FEATURE_FRAME_INJECTION_SUPPORT
/**
 * hdd_is_monitor_tx_dev() - detect monitor-mode netdev tx context
 * @adapter: HDD adapter bound to @dev
 * @dev: Linux net device receiving tx frame
 *
 * Return: true if tx path should be treated as monitor injection
 */
bool hdd_is_monitor_tx_dev(struct hdd_adapter *adapter,
				  struct net_device *dev)
{
	if (!adapter || !dev)
		return false;

	if (adapter->device_mode == QDF_MONITOR_MODE)
		return true;

	if (dev->type == ARPHRD_IEEE80211_RADIOTAP)
		return true;

	if (dev->ieee80211_ptr &&
	    dev->ieee80211_ptr->iftype == NL80211_IFTYPE_MONITOR)
		return true;

	return false;
}

/**
 * hdd_monitor_mode_tx_inject() - inject frame from monitor netdev
 * @adapter: HDD adapter
 * @dev: net_device carrying frame
 * @skb: Tx skb containing radiotap + 802.11, or raw 802.11 frame
 *
 * Return: None
 */
void hdd_monitor_mode_tx_inject(struct hdd_adapter *adapter,
				       struct net_device *dev,
				       struct sk_buff *skb)
{
	static bool mon_tx_path_logged;
	static bool mon_ctx_force_logged;
	struct inject_frame_req *req;
	uint8_t *frame_data;
	uint16_t rtap_len;
	uint32_t frame_len;
	uint64_t now;
	QDF_STATUS status;
	bool has_radiotap = false;

	if (!adapter || !adapter->injection_ctx || !skb)
		goto drop;

	/*
	 * Monitor TX can be reached even when adapter->device_mode has not been
	 * switched to QDF_MONITOR_MODE. Keep injection context aligned with the
	 * actual netdev iftype seen on the TX path.
	 */
	if (!adapter->injection_ctx->is_monitor_mode) {
		adapter->injection_ctx->is_monitor_mode = true;
		if (!mon_ctx_force_logged) {
			hdd_warn("monitor tx: forcing injection monitor context on adapter vdev=%u iftype=%d",
				 adapter->deflink->vdev_id,
				 (dev && dev->ieee80211_ptr) ?
				 dev->ieee80211_ptr->iftype : -1);
			mon_ctx_force_logged = true;
		}
	}

	if (skb->len < 10) {
		hdd_err_rl("monitor tx: invalid skb len %u", skb->len);
		goto drop;
	}

	/*
	 * Prefer radiotap format (normal for monitor TX), but allow fallback to
	 * raw 802.11 if userspace or netdev path does not prepend radiotap.
	 */
	/* radiotap header is fixed 8 bytes: u8 version, u8 pad, __le16 len, __le32 present.
	 * Parse manually to avoid <net/ieee80211_radiotap.h> whose enum members clash
	 * with qcacld's cds_ieee80211_common_i.h macros (IEEE80211_CHAN_*). */
	if (skb->len >= 8 && skb->data[0] == 0) {
		rtap_len = le16_to_cpu(*(const __le16 *)(skb->data + 2));
		if (rtap_len >= 8 && rtap_len < skb->len)
			has_radiotap = true;
	}

	if (has_radiotap) {
		frame_data = skb->data + rtap_len;
		frame_len = skb->len - rtap_len;
	} else {
		frame_data = skb->data;
		frame_len = skb->len;
		hdd_warn_rl("monitor tx: no radiotap header (dev_type=%u), using raw 802.11 len=%u",
			    dev ? dev->type : 0, frame_len);
	}

	if (!frame_len || frame_len > HDD_FRAME_INJECT_MAX_SIZE) {
		hdd_err_rl("monitor tx: invalid 802.11 frame length %u", frame_len);
		goto drop;
	}

	if (!mon_tx_path_logged) {
		hdd_warn("monitor tx path active: mode=%d iftype=%d dev_type=%u radiotap=%u skb_len=%u frame_len=%u vdev=%u",
			 adapter->device_mode,
			 (dev && dev->ieee80211_ptr) ? dev->ieee80211_ptr->iftype : -1,
			 dev ? dev->type : 0, has_radiotap ? 1 : 0,
			 skb->len, frame_len, adapter->deflink->vdev_id);
		mon_tx_path_logged = true;
	}

	req = qdf_mem_malloc_atomic(sizeof(*req));
	if (!req)
		goto drop;

	req->frame_data = qdf_mem_malloc_atomic(frame_len);
	if (!req->frame_data) {
		qdf_mem_free(req);
		goto drop;
	}

	qdf_mem_copy(req->frame_data, frame_data, frame_len);

	now = qdf_get_log_timestamp();

	req->frame_len = frame_len;
	req->tx_flags = 0;
	req->retry_count = 0;
	req->tx_rate = 0;
	req->timestamp = now;
	req->session_id = (uint32_t)now;
	req->submit_time = now;
	req->queue_time = 0;
	req->process_time = 0;
	req->complete_time = 0;

	/* Defer ALL processing to the worker (process context). Calling the
	 * synchronous hdd_process_frame_injection() here crashed: this runs in
	 * the atomic netdev-xmit context. Just enqueue + schedule the worker. */
	req->queue_time = qdf_get_log_timestamp();
	qdf_spin_lock_bh(&adapter->injection_ctx->queue_lock);
	status = qdf_list_insert_back(&adapter->injection_ctx->injection_queue,
				      &req->node);
	qdf_spin_unlock_bh(&adapter->injection_ctx->queue_lock);
	if (QDF_IS_STATUS_ERROR(status)) {
		qdf_mem_free(req->frame_data);
		qdf_mem_free(req);
	} else {
		qdf_sched_work(0, &adapter->injection_ctx->queue_work);
	}

drop:
	kfree_skb(skb);
}
#endif
