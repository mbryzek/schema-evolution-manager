#!/usr/bin/env ruby
#
# This scripts creates the actual release of schema-evolution-manager - runs all the
# tests, and if they pass, updates VERSION file and creates the git tag.
#
# == Usage
#  ./util/create-release.rb                     # asks for the version; pushes nothing
#  ./util/create-release.rb --apply             # releases origin/main as the next micro version
#  ./util/create-release.rb --apply --version 0.10.0
#  ./util/create-release.rb --apply --version 0.9.66   # in a checkout of tag 0.9.66: publishes it
#
# --apply asks nothing and publishes: it releases origin/main as fetched
# now, commits the version bump, pushes that commit and its tag to origin
# together, and pushes the gem. Homebrew's formula follows the tag. A
# tip of origin/main that already carries a release tag is released:
# that is success with nothing to do, so a second run is harmless.
# This untagged path is for a person's run. devops' rollout releases this
# repo the other way: it cuts tag V first and then runs `--apply --version V`
# in a checkout of that tag (devops' Rollout_release_kind), described below.
#
# --version V in a checkout whose HEAD carries tag V PUBLISHES that tag,
# which somebody else cut (devops' rollout tags first and then runs this
# script in a checkout of the tag): it runs the suite, builds and pushes
# the gem for V (writing V into the version files of the build only), and
# commits the version bump onto origin/main when main's VERSION lags V. No
# tag is created or moved. A gem RubyGems already lists and a main already
# at V are each skipped, so a second run is harmless; a gem push that
# fails exits 1, because a tag with no gem is not a release.
#
# EVERY RELEASE IS ALSO A GITHUB RELEASE at its tag carrying two assets: the
# source tarball schema-evolution-manager-V.tar.gz and sha256sums.txt
# naming its checksum (Release.write_assets). They are what devops'
# Inventory installs sem-apply from, a release file and its checksum source,
# in place of GitHub's tag archive, which publishes no checksum. They are
# published through `gh` (ReleaseAssets.publish); a rerun uploads only the
# assets a release still lacks and never replaces one already published.
#

load File.join(File.dirname(__FILE__), '../lib/schema-evolution-manager.rb')
load File.join(File.dirname(__FILE__), 'release.rb')
require 'tmpdir'
require 'fileutils'
SchemaEvolutionManager::Library.set_verbose(true)

Lib = SchemaEvolutionManager::Library
Pre = SchemaEvolutionManager::Preconditions
Release = SchemaEvolutionManager::Release

SEM_VERSION_PATH = "lib/schema-evolution-manager/sem_version.rb"
# The files a release writes its version into, relative to the checkout.
VERSION_FILES = ["VERSION", "README.md", "Gemfile.lock", SEM_VERSION_PATH]

# ci/build.fast.sh starts a throwaway Postgres container for the suite and streams
# the rspec output here, so a failing spec is readable rather than captured.
def run_tests
  puts "Running Tests"
  system("./%s" % Release::BUILD_SCRIPT) || Pre.check_state(false, "Tests failed (exit %s)" % $?.exitstatus)
  puts "All tests passed"
end

# Writes +version+ into VERSION, README.md, Gemfile.lock and sem_version.rb under +dir+.
def write_version_files(dir, version)
  readme_path = File.join(dir, "README.md")
  new_readme = Release.readme_with_version(IO.read(readme_path), version)
  Pre.check_state(!new_readme.nil?, "Failed to update %s" % readme_path)
  puts "Update version in %s" % readme_path
  File.open(readme_path, "w") { |out| out << new_readme }

  lock_path = File.join(dir, "Gemfile.lock")
  new_lock = Release.gemfile_lock_with_version(IO.read(lock_path), version)
  Pre.check_state(!new_lock.nil?, "Failed to update %s" % lock_path)
  puts "Update version in %s" % lock_path
  File.open(lock_path, "w") { |out| out << new_lock }

  sem_version_path = File.join(dir, SEM_VERSION_PATH)
  puts "Updating version in %s" % sem_version_path
  File.open(sem_version_path, "w") { |out| out << Release.sem_version_source(version) }

  version_path = File.join(dir, "VERSION")
  puts "Writing version[%s] to %s" % [version, version_path]
  File.open(version_path, "w") { |out| out << version << "\n" }
end

# The GitHub release at a tag and its two assets (see the header).
module ReleaseAssets

  # The release assets of +version+ built from the checkout's tracked files
  # as they are on disk (so with the version files a publish run wrote),
  # stamped with HEAD's commit time. Returns their paths, tarball first.
  def ReleaseAssets.build(version, out_dir)
    paths = Lib.system_or_error(["git", "ls-files", "-z"]).split("\0").reject(&:empty?)
    mtime = Lib.system_or_error(["git", "log", "-1", "--format=%ct", "HEAD"]).strip.to_i
    Release.write_assets(".", paths, version, mtime, out_dir)
  end

  # Publishes +assets+ on the GitHub release at tag +version+, creating the
  # release when the tag has none and uploading only the assets an existing
  # one lacks. True once the release carries every asset.
  def ReleaseAssets.publish(version, assets)
    repo = Release::GITHUB_REPO
    view = `gh release view #{version} --repo #{repo} --json assets 2>&1`
    if $?.success?
      missing = Release.missing_assets(version, Release.release_asset_names(view))
      if missing.empty?
        puts "The GitHub release at %s already carries %s" % [version, Release.asset_names(version).join(" and ")]
        return true
      end
      files = assets.select { |a| missing.include?(File.basename(a)) }
      ok = system("gh", "release", "upload", version, *files, "--repo", repo)
    elsif view.downcase.include?("not found")
      ok = system("gh", "release", "create", version, *assets, "--repo", repo, "--verify-tag",
                  "--title", version, "--notes", "schema-evolution-manager %s" % version)
    else
      puts "Could not read the GitHub release at %s: %s" % [version, view.strip]
      return false
    end
    puts(ok ? "Published %s on the GitHub release at %s" % [assets.map { |a| File.basename(a) }.join(" and "), version] :
           "gh could not publish the release assets of %s (exit %s)" % [version, $?.exitstatus])
    ok
  end

end

# Publishes a tag somebody else cut, from a checkout of it (see the header).
module Publish

  MAX_PUSH_ATTEMPTS = 3

  def Publish.run(version, apply)
    puts "HEAD is tagged %s and --version names it: publishing that tag" % version
    run_tests
    assets_dir = Dir.mktmpdir("sem-assets-")
    gem_file, assets = Publish.build(version, assets_dir)
    if !apply
      puts "Built %s and %s. Need to:" % [gem_file, assets.join(", ")]
      puts "  gem push %s" % gem_file
      puts "  publish %s on the GitHub release at tag %s" % [assets.join(" and "), version]
      puts "  commit the version bump to %s onto main" % version
      return
    end
    Publish.push_gem(version, gem_file)
    if !ReleaseAssets.publish(version, assets)
      puts "ERROR: tag %s has no GitHub release carrying %s. Re-run this command once gh can publish it" % [version, Release.asset_names(version).join(" and ")]
      exit(1)
    end
    Publish.bump_main(version)
    puts "Published %s" % version
  end

  # Builds the gem for +version+ from the tag's tree, and the release
  # assets into +assets_dir+, with the version files written for the build
  # and restored after it, so the checkout is left exactly as it was found.
  # Returns the gem file and the asset paths.
  def Publish.build(version, assets_dir)
    write_version_files(".", version)
    begin
      Lib.system_or_error(["gem", "build", "schema-evolution-manager.gemspec"])
      assets = ReleaseAssets.build(version, assets_dir)
    ensure
      Lib.system_or_error(["git", "checkout", "--", *VERSION_FILES])
    end
    gem_file = "schema-evolution-manager-%s.gem" % version
    Pre.check_state(File.exist?(gem_file), "gem build wrote no %s" % gem_file)
    [gem_file, assets]
  end

  def Publish.push_gem(version, gem_file)
    listed = `gem list --remote --exact --all schema-evolution-manager 2>/dev/null`
    if $?.success? && Release.published_versions(listed).include?(version)
      puts "RubyGems already lists schema-evolution-manager %s; nothing to push" % version
      return
    end
    if system("gem", "push", gem_file, :in => File::NULL)
      puts "Pushed %s to RubyGems" % gem_file
    else
      puts "ERROR: gem push of %s failed (exit %s); tag %s has no gem. Re-run this command once RubyGems accepts the push" % [gem_file, $?.exitstatus, version]
      exit(1)
    end
  end

  # Commits the version bump onto origin/main when main's VERSION lags
  # +version+, in a worktree of its own so the tag checkout is untouched.
  # A push that loses a race with another commit to main refetches and
  # tries again.
  def Publish.bump_main(version)
    MAX_PUSH_ATTEMPTS.times do |attempt|
      Lib.system_or_error(["git", "fetch", "origin", "main"])
      main_version = Lib.system_or_error(["git", "show", "origin/main:VERSION"])
      if !Release.main_lags?(main_version, version)
        puts "origin/main is at version %s; no version bump needed" % main_version.strip
        return
      end
      dir = Dir.mktmpdir("sem-release-")
      begin
        Lib.system_or_error(["git", "worktree", "add", "--detach", dir, "origin/main"])
        write_version_files(dir, version)
        # Release.bump_subject is how devops and platform tell this commit from a change.
        Lib.system_or_error(["git", "-C", dir, "commit", "-m", Release.bump_subject(version), *VERSION_FILES])
        if system("git", "-C", dir, "push", "origin", "HEAD:refs/heads/main")
          puts "Pushed the version bump to %s onto origin/main" % version
          return
        end
        puts "Push of the version bump lost a race with main (attempt %s of %s)" % [attempt + 1, MAX_PUSH_ATTEMPTS]
      ensure
        system("git", "worktree", "remove", "--force", dir)
        FileUtils.rm_rf(dir)
      end
    end
    puts "ERROR: could not push the version bump to %s onto origin/main after %s attempts" % [version, MAX_PUSH_ATTEMPTS]
    exit(1)
  end

end

opts = Release.parse_args(ARGV)
apply = opts[:apply]

Dir.chdir(File.join(File.dirname(__FILE__), ".."))

dirty_files = Lib.system_or_error(["git", "status", "--porcelain"]).strip
Pre.check_state(dirty_files == "", "Local checkout is dirty:\n%s" % dirty_files)

if apply
  Lib.system_or_error(["git", "fetch", "--tags", "origin", "main"])
end

tags_at_head = Lib.system_or_error(["git", "tag", "--points-at", "HEAD"]).split
requested = opts[:version]
publishing = !requested.nil? && Release.release_tags(tags_at_head).include?(requested)

# Publishing reads a tag, which main has usually moved past; every other
# --apply run releases origin/main itself.
if apply && !publishing
  head = Lib.system_or_error(["git", "rev-parse", "HEAD"])
  main = Lib.system_or_error(["git", "rev-parse", "origin/main"])
  Pre.check_state(head == main, "--apply releases origin/main (%s), and this checkout is at %s" % [main, head])
end

current = SchemaEvolutionManager::Version.read.to_version_string
puts "Current version is %s" % current

if !apply && requested.nil? && Release.release_tags(tags_at_head).empty?
  requested = SchemaEvolutionManager::Ask.for_string("New version:", :default => SchemaEvolutionManager::Version.parse(current).next_micro.to_version_string)
end

outcome, value = Release.decide(current, tags_at_head, Lib.git_tags, requested)
case outcome
when :already
  puts "HEAD is already released as %s; nothing to release" % value
  exit(0)
when :refuse
  puts "ERROR: %s" % value
  exit(1)
when :publish
  Publish.run(value, apply)
  exit(0)
end
new_version = value

run_tests
write_version_files(".", new_version)

# Release.bump_subject is how devops and platform tell this commit from a change.
Lib.system_or_error(["git", "commit", "--allow-empty", "-m", Release.bump_subject(new_version), *VERSION_FILES])

puts "Creating git tag[%s]" % new_version
Lib.system_or_error(["git", "tag", "-a", "-m", new_version, new_version])

gem_file = "schema-evolution-manager-%s.gem" % new_version
Lib.system_or_error(["gem", "build", "schema-evolution-manager.gemspec"])
assets = ReleaseAssets.build(new_version, Dir.mktmpdir("sem-assets-"))

if !apply
  puts "Release tag[%s] created. Need to:" % new_version
  puts "  git push origin"
  puts "  git push --tags origin"
  puts "  gem push %s" % gem_file
  puts "  publish %s on the GitHub release at tag %s" % [assets.join(" and "), new_version]
  exit(0)
end

# One atomic push: origin gets the version commit and its tag together, or
# neither when main moved since the fetch above.
Lib.system_or_error(["git", "push", "--atomic", "origin", "HEAD:refs/heads/main", "refs/tags/%s" % new_version])
puts "Released %s: origin/main and tag %s pushed" % [new_version, new_version]

# The tag is the release Homebrew follows, so a gem push that fails (no
# RubyGems credentials on this machine) leaves the release out and says
# what is left.
if system("gem", "push", gem_file, :in => File::NULL)
  puts "Pushed %s to RubyGems" % gem_file
else
  puts "WARNING: gem push failed; the tag is released. Publish the gem from a checkout of %s with: gem push %s" % [new_version, gem_file]
end

# The same for the GitHub release: rerunning `--apply --version V` in a
# checkout of tag V publishes what is missing.
if !ReleaseAssets.publish(new_version, assets)
  puts "WARNING: the tag is released without its GitHub release assets. Publish them from a checkout of %s with: ./util/create-release.rb --apply --version %s" % [new_version, new_version]
end
