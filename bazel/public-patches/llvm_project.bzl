"""Module extension to configure LLVM"""

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")
load("@llvm-raw//utils/bazel:configure.bzl", "DEFAULT_TARGETS")

_ZIG_AMDGPU_BZL = """\
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load(":zig_amdgpu_config.bzl", "PYTHON_EXE", "VC_DIR", "WINSDK_VER", "ZIG_EXE")

def _zig_amdgpu_desc_obj_impl(ctx):
    out = ctx.actions.declare_file("AMDGPUMCTargetDesc.obj")
    params = ctx.actions.declare_file("AMDGPUMCTargetDesc.zig.params")

    hdrs = []
    defines = []
    includes = []
    sys_includes = []
    ws_root = ctx.label.workspace_root

    def _add_inc(path):
        if path and path not in includes:
            includes.append(path)

    def _add_sys(path):
        if path and path not in sys_includes:
            sys_includes.append(path)

    for rel in ctx.attr.extra_includes:
        if ws_root:
            _add_inc(ws_root + "/llvm/" + rel)
            _add_inc(ctx.bin_dir.path + "/" + ws_root + "/llvm/" + rel)
        else:
            _add_inc("llvm/" + rel)
            _add_inc(ctx.bin_dir.path + "/llvm/" + rel)

    for dep in ctx.attr.deps:
        if CcInfo not in dep:
            continue
        cc = dep[CcInfo].compilation_context
        hdrs.append(cc.headers)
        for d in cc.defines.to_list():
            defines.append(d)
        for i in cc.includes.to_list():
            _add_inc(i)
        for i in cc.quote_includes.to_list():
            _add_inc(i)
        for i in cc.system_includes.to_list():
            _add_sys(i)

    lines = []
    for d in defines:
        lines.append("-D" + d)
    for i in includes:
        lines.append("-I" + i)
    for i in sys_includes:
        lines.append("-isystem=" + i)

    ctx.actions.write(
        output = params,
        content = "\\n".join(lines) + "\\n",
    )

    mode = ctx.var.get("COMPILATION_MODE", "fastbuild")
    args = ctx.actions.args()
    args.add(ctx.file._script.path)
    args.add("--zig", ZIG_EXE)
    args.add("--source", ctx.file.src.path)
    args.add("--output", out.path)
    args.add("--params", params.path)
    args.add("--mode", mode)
    if VC_DIR:
        args.add("--vc", VC_DIR)
    if WINSDK_VER:
        args.add("--winsdk", WINSDK_VER)

    ctx.actions.run(
        executable = PYTHON_EXE,
        arguments = [args],
        inputs = depset(
            [ctx.file.src, params, ctx.file._script] + ctx.files.extra_hdrs,
            transitive = hdrs,
        ),
        outputs = [out],
        mnemonic = "ZigAMDGPUDesc",
        progress_message = "Compiling AMDGPUMCTargetDesc.cpp with Zig Clang (MSVC ABI)",
    )
    return [DefaultInfo(files = depset([out]))]

zig_amdgpu_desc_obj = rule(
    implementation = _zig_amdgpu_desc_obj_impl,
    attrs = {
        "src": attr.label(allow_single_file = True, mandatory = True),
        "deps": attr.label_list(),
        "extra_hdrs": attr.label_list(allow_files = True),
        "extra_includes": attr.string_list(),
        "_script": attr.label(
            default = ":compile_amdgpu_desc.py",
            allow_single_file = True,
        ),
    },
)
"""

def _patch_amdgpu_desc_on_windows(repository_ctx):
    # Only activate when building AMDGPU on a Windows host with Zig available.
    if not repository_ctx.os.name.lower().startswith("windows"):
        return
    if "AMDGPU" not in repository_ctx.attr.targets:
        return
    zig_exe = repository_ctx.getenv("MOJO_WINDOWS_ZIG")
    if not zig_exe:
        return
    python_exe = repository_ctx.which("python") or repository_ctx.which("python3")
    if not python_exe:
        fail("Python is required on PATH to compile AMDGPUMCTargetDesc.cpp with Zig Clang.")
    vc_dir = repository_ctx.getenv("BAZEL_VC") or ""
    winsdk = repository_ctx.getenv("BAZEL_WINSDK_FULL_VERSION") or ""

    script_src = repository_ctx.path(repository_ctx.attr._amdgpu_script)
    repository_ctx.file("llvm/compile_amdgpu_desc.py", repository_ctx.read(script_src))
    repository_ctx.file(
        "llvm/zig_amdgpu_config.bzl",
        "PYTHON_EXE = {}\nZIG_EXE = {}\nVC_DIR = {}\nWINSDK_VER = {}\n".format(
            repr(str(python_exe)),
            repr(zig_exe),
            repr(vc_dir),
            repr(winsdk),
        ),
    )
    repository_ctx.file("llvm/zig_amdgpu.bzl", _ZIG_AMDGPU_BZL)

    build_path = repository_ctx.path("llvm/BUILD.bazel")
    content = repository_ctx.read(build_path.realpath)
    old_exclude = 'exclude = ["lib/Target/Hexagon/Utils/*"] if target["name"] == "Hexagon" else [],'
    new_srcs_tail = (
        'exclude = (["lib/Target/Hexagon/Utils/*"] if target["name"] == "Hexagon" else []) '
        + '+ (["lib/Target/AMDGPU/MCTargetDesc/AMDGPUMCTargetDesc.cpp"] if target["name"] == "AMDGPU" else []),'
        + '\n        ) + (select({\n'
        + '            "@platforms//os:windows": [":AMDGPUMCTargetDesc_win_obj"],\n'
        + '            "//conditions:default": ["lib/Target/AMDGPU/MCTargetDesc/AMDGPUMCTargetDesc.cpp"],\n'
        + '        }) if target["name"] == "AMDGPU" else []),'
    )
    marker = '        srcs = glob(\n            [\n                "lib/Target/" + target["name"] + "/MCTargetDesc/*.cpp",'
    if marker not in content or content.count(old_exclude) < 2:
        fail("Unexpected llvm/BUILD.bazel layout while patching AMDGPUUtilsAndDesc for Zig Clang.")
    # Replace only the first occurrence inside AMDGPUUtilsAndDesc's srcs glob.
    idx = content.index(marker)
    exc_idx = content.index(old_exclude, idx)
    close_idx = content.index("),", exc_idx)
    patched = (
        'load(":zig_amdgpu.bzl", "zig_amdgpu_desc_obj")\n'
        + content[:exc_idx]
        + new_srcs_tail
        + content[close_idx + 2:]
    )
    loop_end = "] for target in llvm_all_target_lib_list]"
    end_idx = patched.index(loop_end) + len(loop_end)
    rule_decl = """

zig_amdgpu_desc_obj(
    name = "AMDGPUMCTargetDesc_win_obj",
    src = "lib/Target/AMDGPU/MCTargetDesc/AMDGPUMCTargetDesc.cpp",
    extra_hdrs = glob(
        [
            "lib/Target/AMDGPU/*.h",
            "lib/Target/AMDGPU/*.def",
            "lib/Target/AMDGPU/*.inc",
            "lib/Target/AMDGPU/MCTargetDesc/*.h",
            "lib/Target/AMDGPU/MCTargetDesc/*.def",
            "lib/Target/AMDGPU/Utils/*.h",
        ],
        allow_empty = True,
    ),
    extra_includes = [
        "include",
        "lib/Target/AMDGPU",
    ],
    deps = [
        ":AMDGPUCommonTableGen",
        ":AMDGPUInfo",
        ":BinaryFormat",
        ":CodeGen",
        ":CodeGenTypes",
        ":Core",
        ":DebugInfoCodeView",
        ":MC",
        ":MCDisassembler",
        ":Support",
        ":Target",
        ":config",
    ],
)
"""
    patched = patched[:end_idx] + rule_decl + patched[end_idx:]
    repository_ctx.delete("llvm/BUILD.bazel")
    repository_ctx.file("llvm/BUILD.bazel", patched)

def _llvm_configure_wrapper_impl(repository_ctx):
    # Re-use upstream configure.bzl directly by invoking its logic through the
    # same overlay + vars + targets generation, then patch AMDGPUUtilsAndDesc.
    src_root = repository_ctx.path(Label("@llvm-raw//:WORKSPACE")).dirname
    overlay_root = src_root.get_child("utils/bazel/llvm-project-overlay")
    target_root = repository_ctx.path(".")
    stack = ["."]
    for _ in range(1000000):
        rel_dir = stack.pop()
        overlay_entries = {}
        for entry in overlay_root.get_child(rel_dir).readdir():
            name = entry.basename
            overlay_entries[name] = None
            full_rel_path = rel_dir + "/" + name
            if entry.is_dir:
                stack.append(full_rel_path)
            else:
                repository_ctx.symlink(
                    overlay_root.get_child(full_rel_path),
                    target_root.get_child(full_rel_path),
                )
        for src_entry in src_root.get_child(rel_dir).readdir():
            if src_entry.basename in overlay_entries:
                continue
            repository_ctx.symlink(src_entry, target_root.get_child(rel_dir + "/" + src_entry.basename))
        if not stack:
            break

    def _extract(llvm_cmake):
        c = {
            "CMAKE_CXX_STANDARD": None,
            "LLVM_VERSION_MAJOR": None,
            "LLVM_VERSION_MINOR": None,
            "LLVM_VERSION_PATCH": None,
            "LLVM_VERSION_SUFFIX": None,
        }
        for line in repository_ctx.read(src_root.get_child(llvm_cmake)).splitlines():
            setfoo = line.partition("(")
            if setfoo[1] != "(" or setfoo[0].strip().lower() != "set":
                continue
            kv = setfoo[2].strip()
            i = kv.find(" ")
            if i < 0:
                continue
            k = kv[:i]
            if k == "LLVM_REQUIRED_CXX_STANDARD":
                k = "CMAKE_CXX_STANDARD"
                c[k] = None
            if k not in c or c[k] != None:
                continue
            c[k] = kv[i:].strip().partition(")")[0].partition(" ")[0]
        c["LLVM_VERSION"] = "{}.{}.{}".format(c["LLVM_VERSION_MAJOR"], c["LLVM_VERSION_MINOR"], c["LLVM_VERSION_PATCH"])
        c["PACKAGE_VERSION"] = "{}.{}.{}{}".format(c["LLVM_VERSION_MAJOR"], c["LLVM_VERSION_MINOR"], c["LLVM_VERSION_PATCH"], c["LLVM_VERSION_SUFFIX"])
        return c

    vars = _extract("llvm/CMakeLists.txt")
    version = {k: v for k, v in _extract("cmake/Modules/LLVMVersion.cmake").items() if v != None}
    vars.update(version)
    fci = "# Generated from llvm/CMakeLists.txt\n\n"
    fcd = "\nllvm_vars={\n"
    for k, v in vars.items():
        fci += '{} = "{}"\n'.format(k, v)
        fcd += '    "{}": "{}",\n'.format(k, v)
    repository_ctx.file("vars.bzl", content = fci + fcd + "}\n")

    helper = src_root.get_child("llvm/include/llvm/Transforms/IPO/InstrumentorRuntimeHelper.h")
    repository_ctx.file(
        "llvm/instrumentor.bzl",
        content = "INSTRUMENTOR_RUNTIME_HELPER = {}\n".format(repr(repository_ctx.read(helper.realpath))),
        executable = False,
    )
    llvm_targets = repository_ctx.attr.targets
    llvm_optional_targets = repository_ctx.attr.optional_targets
    repository_ctx.file(
        "llvm/targets.bzl",
        content = "llvm_targets = " + str(llvm_targets) + "\n" +
                  "llvm_optional_targets = " + str(llvm_optional_targets) + "\n",
        executable = False,
    )
    bolt_targets = [t for t in llvm_targets if t in ["AArch64", "X86", "RISCV"]]
    repository_ctx.file(
        "bolt/targets.bzl",
        content = "bolt_targets = " + str(bolt_targets),
        executable = False,
    )
    _patch_amdgpu_desc_on_windows(repository_ctx)
    if hasattr(repository_ctx, "repo_metadata"):
        return repository_ctx.repo_metadata(reproducible = False)

_llvm_configure = repository_rule(
    implementation = _llvm_configure_wrapper_impl,
    attrs = {
        "targets": attr.string_list(default = DEFAULT_TARGETS),
        "optional_targets": attr.string_list(default = []),
        "_amdgpu_script": attr.label(
            default = Label("//windows:compile_amdgpu_desc.py"),
            allow_single_file = True,
        ),
    },
    environ = ["MOJO_WINDOWS_ZIG", "BAZEL_VC", "BAZEL_WINSDK_FULL_VERSION"],
)

# Mirrors the pyyaml repo that upstream's own llvm_repos_extension defines, so
# that @pyyaml//:yaml resolves from the generated llvm-project repo.
_PYYAML_CONTENT = """\
load("@rules_python//python:defs.bzl", "py_library")

package(
    default_visibility = ["//visibility:public"],
    # BSD/MIT-like license (for PyYAML)
    licenses = ["notice"],
)

py_library(
    name = "yaml",
    srcs = glob(["yaml/*.py"]),
)
"""

# Stands in for upstream's linux_uapi_setup, which downloads a Debian package
# (llvm/llvm-project#216868) that our downloader config blocks. Only label
# resolution needs this repo, never its headers.
def _linux_uapi_stub_impl(repository_ctx):
    repository_ctx.file("BUILD.bazel", """\
load("@rules_cc//cc:defs.bzl", "cc_library")

cc_library(
    name = "linux_uapi_headers",
    visibility = ["//visibility:public"],
)
""")

_linux_uapi_stub = repository_rule(implementation = _linux_uapi_stub_impl)

BACKENDS = [
    "AArch64",
    "RISCV",
    "X86",
]

def _llvm_project_impl(module_ctx):
    # Check the raw names before they collapse into dictionaries: a repeated or
    # overlapping name is a configuration mistake, not something to merge.
    targets = {t: None for t in BACKENDS}
    optional_targets = {}
    for mod in module_ctx.modules:
        for tag in mod.tags.configure:
            for t in tag.extra_targets:
                if t in targets:
                    fail("LLVM target {} is listed more than once in extra_targets or is a default backend".format(t))
                targets[t] = None
            for t in tag.optional_targets:
                if t in optional_targets:
                    fail("LLVM target {} is listed more than once in optional_targets".format(t))
                optional_targets[t] = None
    for t in optional_targets:
        if t in targets:
            fail("LLVM target {} is listed both as builtin and in optional_targets".format(t))

    # The Windows bootstrap can leave AMDGPU out of the default LLVM link.
    # Its generated register tables can exhaust MSVC's available memory.
    if module_ctx.getenv("MOJO_WINDOWS_OPTIONAL_AMDGPU") == "1" and "AMDGPU" in targets:
        optional_targets["AMDGPU"] = targets.pop("AMDGPU")

    # llvm-libc's build rules reference @linux_uapi and @pyyaml. Upstream
    # supplies both from its own llvm_repos_extension, which we do not use, so
    # define them here or label resolution inside the generated llvm-project
    # repo fails. We never build llvm-libc, but Bazel still has to resolve the
    # labels: libc:hdrgen entered the transitive closure in this LLVM bump
    # (llvm/llvm-project#218992, #218993), and the @linux_uapi reference sits in
    # a select() branch, which Bazel resolves whether or not it is selected.
    _linux_uapi_stub(name = "linux_uapi")
    http_archive(
        name = "pyyaml",
        build_file_content = _PYYAML_CONTENT,
        sha256 = "f0a35d7f282a6d6b1a4f3f3965ef5c124e30ed27a0088efb97c0977268fd671f",
        strip_prefix = "pyyaml-5.1/lib3",
        url = "https://github.com/yaml/pyyaml/archive/refs/tags/5.1.zip",
    )

    _llvm_configure(
        name = "llvm-project",
        targets = sorted(targets.keys()),
        optional_targets = sorted(optional_targets.keys()),
    )

    return module_ctx.extension_metadata(reproducible = True)

_configure = tag_class(
    attrs = {
        "extra_targets": attr.string_list(
            doc = "Additional LLVM backends to configure alongside default backends.",
        ),
        "optional_targets": attr.string_list(
            doc = "LLVM backends whose libraries exist but are linked only by " +
                  "targets that depend on them explicitly. They stay out of " +
                  "the default aggregates, the LLVM shared library, " +
                  "Targets.def and the LLVM_HAS_<T>_TARGET defines.",
        ),
    },
)

# NOTE: exported as `llvm_configure` (not `llvm_project`) on purpose: the
# canonical bzlmod repo name is derived from the extension symbol, so this keeps
# it `@@+llvm_configure+llvm-project`. Renaming
# the symbol would rename the repo and break those references.
llvm_configure = module_extension(
    implementation = _llvm_project_impl,
    tag_classes = {"configure": _configure},
    doc = "Configures LLVM as `@llvm-project` with the selected backends.",
)
