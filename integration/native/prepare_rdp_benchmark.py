#!/usr/bin/env python3
"""Add the drag/refresh workload to an extracted FreeRDP 3.33.0 sample server."""
import argparse
from pathlib import Path
from shutil import copyfile


def replace_once(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Incompatible FreeRDP sample source near {before!r}")
    return text.replace(before, after, 1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("freerdp", type=Path, help="Disposable extracted FreeRDP source")
    args = parser.parse_args()
    root = args.freerdp / "server/Sample"
    src, header, cmake = (root / name for name in ("sfreerdp.c", "sfreerdp.h", "CMakeLists.txt"))
    source = src.read_text()
    header_text = replace_once(
        header.read_text(), "\trdpContext _p;",
        "\trdpContext _p;\n\tstruct BenchState* benchmark;",
    )
    source = replace_once(
        source, "WINPR_ATTR_NODISCARD\nstatic int open_icon(",
        '#include "rdp_benchmark_fixture.h"\n\nWINPR_ATTR_NODISCARD\nstatic int open_icon(',
    )
    source = replace_once(
        source, "context->activated = TRUE;\n\t// PACKET_COMPR",
        "context->activated = TRUE;\n\tif (getenv(\"ATERMIUS_RDP_BENCH\")) return bench_start(client);\n\t// PACKET_COMPR",
    )
    mouse = source.index("static BOOL tf_peer_mouse_event(")
    relative = source.index("static BOOL tf_peer_rel_mouse_event(", mouse)
    mouse_handler = replace_once(
        source[mouse:relative], "\ttest_peer_draw_icon(input->context->peer, x + 10, y);\n\treturn TRUE;",
        """\ttestPeerContext* context = (testPeerContext*)input->context;
\tif (context->benchmark && context->benchmark->ready &&
\t    (flags & PTR_FLAGS_MOVE) && (x == 1 || x == 2) && y < 1024)
\t\treturn bench_frame(input->context->peer, y, x == 2);
\ttest_peer_draw_icon(input->context->peer, x + 10, y);\n\treturn TRUE;""",
    )
    source = source[:mouse] + mouse_handler + source[relative:]
    source = replace_once(
        source, "\tif (!freerdp_settings_set_bool(settings, FreeRDP_RdpSecurity, TRUE))",
        "\tif (!freerdp_settings_set_bool(settings, FreeRDP_SupportGraphicsPipeline, TRUE))\n"
        "\t\tgoto fail;\n\tif (!freerdp_settings_set_bool(settings, FreeRDP_RdpSecurity, TRUE))",
    )
    source = replace_once(
        source, "handles[count++] = channelHandle;\n\t\tstatus = WaitForMultipleObjects(count, handles, FALSE, INFINITE);",
        "handles[count++] = channelHandle;\n\t\tstatus = WaitForMultipleObjects(count, handles, FALSE, 100);",
    )
    source = replace_once(
        source, "if (WTSVirtualChannelManagerCheckFileDescriptor(context->vcm) != TRUE)",
        "if (context->activated && WTSVirtualChannelManagerCheckFileDescriptor(context->vcm) != TRUE)",
    )
    source = replace_once(
        source, "case DRDYNVC_STATE_READY:",
        "case DRDYNVC_STATE_READY:\n\t\t\t\t\tif (!bench_open(client)) goto fail;",
    )
    source = replace_once(
        source, "\nfail:\n\tfreerdp_peer_context_free(client);",
        "\nfail:\n\tif (context) bench_free(context);\n\tfreerdp_peer_context_free(client);",
    )
    cmake_text = replace_once(
        cmake.read_text(), "target_link_libraries(${MODULE_NAME} PRIVATE ${LIBS})",
        """find_path(BENCH_X264_INCLUDE x264.h REQUIRED)
find_library(BENCH_X264_LIBRARY x264 REQUIRED)
target_include_directories(${MODULE_NAME} PRIVATE ${BENCH_X264_INCLUDE})
target_link_libraries(${MODULE_NAME} PRIVATE ${LIBS} ${BENCH_X264_LIBRARY})
""",
    )
    copyfile(Path(__file__).with_name("rdp_benchmark_fixture.h"), root / "rdp_benchmark_fixture.h")
    src.write_text(source)
    header.write_text(header_text)
    cmake.write_text(cmake_text)


if __name__ == "__main__":
    main()
