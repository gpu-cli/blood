/*
 * A bound for the wait between two probes. ngtcp2 doubles that wait for each probe that nobody answers (RFC 9002 section 6.2) and has
 * no public way to bound it, so this reads and lowers its counter. It touches neither keys nor packets nor the congestion window.
 */

#include "ngtcp2_conn.h"

void bq_bound_probe_wait(ngtcp2_conn *conn, uint64_t most_ns, uint64_t now_ns);

/* Takes doublings back until the wait is within the bound, but never the first, so that a path that is only slow isn't probed
   without a pause. */
void bq_bound_probe_wait(ngtcp2_conn *conn, uint64_t most_ns, uint64_t now_ns) {
    ngtcp2_conn_stat *stat = &conn->cstat;
    if (!ngtcp2_conn_get_handshake_completed(conn) || stat->pto_count < 2) return;
    size_t before = stat->pto_count;
    ngtcp2_duration wait = ngtcp2_conn_compute_pto(conn, &conn->pktns);
    while (stat->pto_count > 1 && (wait << stat->pto_count) > most_ns) --stat->pto_count;
    if (stat->pto_count != before && stat->loss_detection_timer != UINT64_MAX) ngtcp2_conn_set_loss_detection_timer(conn, now_ns);
}
