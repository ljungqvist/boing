// The jump analysis is shared with the web app: ../src/analysis and ../src/media.
const { getDefaultConfig } = require("expo/metro-config");
const crypto = require("crypto");
const path = require("path");

const config = getDefaultConfig(__dirname);
config.watchFolders = [path.resolve(__dirname, "../src")];
// Files outside this folder (../src) resolve their packages from here.
config.resolver.nodeModulesPaths = [path.resolve(__dirname, "node_modules")];

// EXPO_PUBLIC_ variables (build number, commit, upload key, …) are inlined when files are transformed, but Metro's
// transform cache does not key on them, and `expo export:embed` skips --reset-cache when CI is set. A build could
// then reuse a cached file with another build's values, or none (uploads refused with 403). Hashed, so the key
// itself never appears in the config.
const publicEnv = Object.keys(process.env)
  .filter((name) => name.startsWith("EXPO_PUBLIC_"))
  .sort()
  .map((name) => `${name}=${process.env[name]}`)
  .join("\n");
config.cacheVersion = [config.cacheVersion ?? "", crypto.createHash("sha256").update(publicEnv).digest("hex")].join(":");

module.exports = config;
