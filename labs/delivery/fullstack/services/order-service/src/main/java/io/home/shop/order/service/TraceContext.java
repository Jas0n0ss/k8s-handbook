package io.home.shop.order.service;

import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.SpanContext;
import io.opentelemetry.api.trace.TraceFlags;
import io.opentelemetry.api.trace.TraceState;

/**
 * W3C traceparent 的最小读写工具。没有 Agent / 没有活动 span 时返回 null，
 * 让 outbox 继续按原来的同步发送路径工作。
 */
final class TraceContext {

    private TraceContext() {
    }

    static String currentTraceParent() {
        SpanContext ctx = Span.current().getSpanContext();
        if (!ctx.isValid()) {
            return null;
        }
        String flags = ctx.getTraceFlags().isSampled() ? "01" : "00";
        return "00-" + ctx.getTraceId() + "-" + ctx.getSpanId() + "-" + flags;
    }

    static SpanContext parse(String traceParent) {
        if (traceParent == null) {
            return SpanContext.getInvalid();
        }
        String[] parts = traceParent.split("-");
        if (parts.length != 4 || !"00".equals(parts[0])) {
            return SpanContext.getInvalid();
        }
        try {
            byte flags = (byte) Integer.parseInt(parts[3], 16);
            return SpanContext.createFromRemoteParent(
                    parts[1], parts[2], TraceFlags.fromByte(flags), TraceState.getDefault());
        } catch (RuntimeException e) {
            return SpanContext.getInvalid();
        }
    }
}
