//===----------------------------------------------------------------------===//
// Copyright (c) 2026, Modular Inc. All rights reserved.
//
// Licensed under the Apache License v2.0 with LLVM Exceptions:
// https://llvm.org/LICENSE.txt
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//===----------------------------------------------------------------------===//

#include "Mojo/Support/max_license/PluginUtils.h"
#include "Mojo/Support/Configuration.h"

#include "llvm/ADT/STLExtras.h"

#ifdef _WIN32
#include "Mojo/Support/WindowsPlugin.h"
#else
#include <dlfcn.h>
#endif
#include <string>

using namespace M;
using namespace KGEN;

//===----------------------------------------------------------------------===//
// Plugin
//===----------------------------------------------------------------------===//

#ifdef _WIN32
void *M::KGEN::lookupPluginSymbol(void *handle, const char *name) {
  return reinterpret_cast<void *>(
      GetProcAddress(static_cast<HMODULE>(handle), name));
}

Plugin::Plugin(const std::string &path) : soPath(path) {
  handle = loadWindowsPlugin(path);
}

Plugin::~Plugin() {
  if (handle)
    FreeLibrary(static_cast<HMODULE>(handle));
}
#else
Plugin::Plugin(const std::string &path)
    : handle(dlopen(path.c_str(), RTLD_NOW | RTLD_LOCAL)), soPath(path) {}

Plugin::~Plugin() {
  if (handle)
    dlclose(handle);
}
#endif

bool Plugin::isLoaded() const { return handle != nullptr; }

//===----------------------------------------------------------------------===//
// PluginManager
//===----------------------------------------------------------------------===//

const PluginManager &PluginManager::get() {
  static const PluginManager manager;
  return manager;
}

PluginManager::PluginManager() {
  ErrorOr<MojoConfig> config = MojoConfig::open();
  if (config.isError())
    return;

  // When neither MODULAR_COMPILER_PLUGINS nor `mojo_plugin_paths` names a
  // plugin, use the platform loader's default search path.
#ifdef _WIN32
  constexpr auto defaultName = "mojo-compiler-plugin.dll";
#else
  constexpr auto defaultName = "libmojo-compiler-plugin.so";
#endif
  for (const std::string &path : config->getPluginPaths(defaultName)) {
    auto plugin = std::make_unique<Plugin>(path);
    if (!plugin->isLoaded())
      continue;
    // A file named both ways can resolve to one handle. A second Plugin for it
    // would contribute its target twice.
    if (llvm::any_of(plugins, [&](const std::unique_ptr<Plugin> &loaded) {
          return loaded->getHandle() == plugin->getHandle();
        }))
      continue;
    plugins.push_back(std::move(plugin));
  }
}
