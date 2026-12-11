import { createClient, createAdminClient } from '@/lib/supabase/server';
import { NextRequest, NextResponse } from 'next/server';
import { getChain } from '@atlasp2p/config';
import { isInternalRequest } from '@/lib/security';

/**
 * Create a network snapshot (manual fallback).
 *
 * The crawler normally saves snapshots after each crawl pass.
 *
 * Usage: curl -X POST -H "Authorization: Bearer $CRON_SECRET" http://localhost:4000/api/cron/snapshots
 */
export async function POST(request: NextRequest) {
  if (!isInternalRequest(request, process.env.CRON_SECRET, process.env.SUPABASE_SERVICE_ROLE_KEY)) {
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  }

  // save_network_snapshot is executable by service_role only
  const { error } = await createAdminClient()
    .rpc('save_network_snapshot', { p_chain: getChain() });

  if (error) {
    console.error('[cron/snapshots] Failed:', error.message);
    return NextResponse.json({ error: 'Failed to create snapshot' }, { status: 500 });
  }

  return NextResponse.json({
    success: true,
    message: 'Snapshot created',
    timestamp: new Date().toISOString(),
  });
}

/**
 * GET endpoint to check last snapshot time
 */
export async function GET() {
  const supabase = await createClient();
  const chain = getChain();

  const { data, error } = await supabase
    .from('network_history')
    .select('snapshot_time, total_nodes, online_nodes')
    .eq('chain', chain)
    .order('snapshot_time', { ascending: false })
    .limit(1)
    .single();

  if (error) {
    if (error.code === 'PGRST116') {
      return NextResponse.json({
        message: 'No snapshots yet',
        count: 0,
      });
    }
    return NextResponse.json({ error: 'Failed to fetch snapshot' }, { status: 500 });
  }

  return NextResponse.json({
    lastSnapshot: data.snapshot_time,
    totalNodes: data.total_nodes,
    onlineNodes: data.online_nodes,
  });
}
