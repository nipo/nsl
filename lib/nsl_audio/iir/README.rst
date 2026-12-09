PCM IIR cascade
===============

``pcm_iir_cascade`` applies ``stage_count_c`` second-order sections to every
channel in each PCM stream beat.  It stores independent
history for every channel and stage.  One multiplier is reused iteratively;
the block accepts no new frame until the previous frame has been emitted.

The flattened coefficient port contains, from its least-significant field,
``b0, b1, b2, a1, a2`` for stage 0, followed by the same fields for each next
stage.  Each field is a value serialized in ``coefficient_format_c``.

For channel ``c`` and section ``s`` the direct-form-I recurrence is::

  y[n] = b0*x[n] + b1*x[n-1] + b2*x[n-2]
                    - a1*y[n-1] - a2*y[n-2]

Products, accumulator and histories are held in ``state_format_c``: each
product and each accumulation step rounds and overflows as that format
states.  A section output is rounded to the outgoing format, following its
rounding and overflow policies, before entering the next section and at
output.
Thus low-pass, band-pass and high-pass behavior is solely a coefficient choice;
``b0=1`` with all other coefficients zero is identity.

All coefficients of a section are latched together when that section starts.
An update therefore takes effect at the next section invocation and existing
filter history remains continuous and defined.  Software should update all
fields while the stream is idle if one frame must use one coefficient bank.
Asserting ``flush_i`` deasserts both stream handshakes immediately; on the next
rising edge it discards an in-flight frame and clears all histories.  Hold it
through at least one rising edge after changing coefficients when a state-free
change is required.

The input beat's TLAST, framing flags, channel sideband, TID and TDEST are
retained.

Latency is data dependent on backpressure and otherwise approximately
``channel_count * stage_count * 7`` processing clocks plus control clocks.
This architecture targets audio-rate streams and favors one shared multiplier
over frame-rate throughput.
