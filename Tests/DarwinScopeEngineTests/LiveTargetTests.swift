import Testing

/// Everything that samples a running program. One at a time, across files too: the programs and the
/// profiler each keep a core busy, and small machines such as GitHub's runners have only three.
@Suite(.serialized) enum LiveTargetTests {}
