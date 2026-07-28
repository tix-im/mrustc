# Rust source registry for mrustc ascent and explicit chain experiments.
#
# The rustc-chain workflow selects the requested entry directly and develops
# mrustc until it compiles that release. Earlier entries are compatibility
# context, not dependencies of the direct build. The `prev` fields are used
# only by the explicitly named `rustc-<version>-chained` experiment packages.
#
# Each entry pins the official source tarball
#   https://static.rust-lang.org/dist/rustc-<version>-src.tar.gz
# as the SRI form of the published `.sha256` file. Only the newest patch
# release of each minor is listed. The design-ascent researcher extends it when
# the target moves past the current tip; hashes must always come from the
# published checksums, never from trust-on-first-use downloads.
{
  # Root of the separate explicit compiler-chain experiment.
  root = "1.90.0";

  # Ordered release catalog, oldest first. `prev` applies only to the opt-in
  # chained package for the same entry.
  chain = [
    { version = "1.91.1"; prev = "1.90.0"; srcHash = "sha256-ONziBdOfYVcSYfBEQjehzp7+y5cOdg2OxNlXr1tEVyM="; }
    { version = "1.92.0"; prev = "1.91.1"; srcHash = "sha256-ng0sp1x+J1/cdYJVv0sDr7PWXRVDYCdGkHyTO2kBw7g="; }
    { version = "1.93.1"; prev = "1.92.0"; srcHash = "sha256-TCMKRLPZyfPO+VCUNxn4OABY0nyR/aXjapqUfvAT4B8="; }
    { version = "1.94.1"; prev = "1.93.1"; srcHash = "sha256-TBQqYl8S4833FsaK4Z9PYNmK0UgmJ7CFebFYOOla1RQ="; }
    { version = "1.95.0"; prev = "1.94.1"; srcHash = "sha256-6puCqD5GlnU3w1ac6db6FoEcBDqW5lE3bDSecCQcpRU="; }
    { version = "1.96.1"; prev = "1.95.0"; srcHash = "sha256-0Km1GYxBhoU4rhKvKAZBY1UdBtzOqxHvCxvJqm6Yt6c="; }
    { version = "1.97.1"; prev = "1.96.1"; srcHash = "sha256-YiwrQpxTy/3A3TpR0DVU6RzWPr7BkSwfVwlkDN/vGp0="; }
  ];
}
