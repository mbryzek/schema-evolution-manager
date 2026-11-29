# The pure half of util/create-release.rb: what a release run decides
# before it touches git, kept here so test/specs/util/release_spec.rb can
# drive it without a checkout.
module SchemaEvolutionManager

  module Release

    USAGE = "usage: util/create-release.rb [--apply] [--version x.y.z]" unless defined?(USAGE)

    # The build script create-release.rb's run_tests runs before it tags,
    # relative to the repository root. test/specs/util/release_spec.rb
    # asserts the tree has it, so renaming the script fails the suite
    # rather than the next release.
    BUILD_SCRIPT = "ci/build.fast.sh" unless defined?(BUILD_SCRIPT)

    # The run's options. --apply releases without asking anything: the
    # next micro version (or --version), committed, tagged and pushed to
    # origin. --apply --version V in a checkout whose HEAD already carries
    # tag V publishes that tag instead (Release.decide). Without --apply
    # the run asks for the version and pushes nothing.
    def Release.parse_args(argv)
      opts = { :apply => false, :version => nil }
      args = argv.dup
      while arg = args.shift
        case arg
        when "--apply"
          opts[:apply] = true
        when "--version"
          value = args.shift.to_s.strip
          Preconditions.check_state(value != "", "--version needs a value. %s" % USAGE)
          opts[:version] = value
        else
          raise "Unknown argument[%s]. %s" % [arg, USAGE]
        end
      end
      opts
    end

    # The release tags among +tags+ (x.y.z, optionally prefixed), newest
    # last.
    def Release.release_tags(tags)
      Library.release_tags(tags).map(&:to_version_string)
    end

    # The version to release, or a refusal. +tags_at_head+ are the tags on
    # the commit being released: one that already carries a release tag is
    # released, which is success with nothing to do.
    #
    # A head that already carries the REQUESTED version's tag is a tag cut
    # by somebody else (devops' rollout tags first, then runs this script
    # in a checkout of that tag): [:publish, version] builds and pushes
    # its gem and brings main's VERSION up to it, rather than reading the
    # tag as a release already made.
    #
    # Returns [:already, tag], [:publish, version], [:release, version] or
    # [:refuse, why].
    def Release.decide(current, tags_at_head, all_tags, requested=nil)
      at_head = Release.release_tags(tags_at_head)
      if requested && !at_head.empty?
        if at_head.include?(requested)
          return [:publish, requested]
        end
        return [:refuse, "HEAD is tagged %s, not the requested %s" % [at_head.join(", "), requested]]
      end
      if !at_head.empty?
        return [:already, at_head.last]
      end

      if requested && !Version.is_valid?(requested)
        return [:refuse, "%s is not a release version (x.y.z)" % requested]
      end
      version = requested ? Version.parse(requested) : Version.parse(current).next_micro
      existing = Release.release_tags(all_tags)
      if existing.include?(version.to_version_string)
        return [:refuse, "%s is already released" % version.to_version_string]
      end
      newest = existing.last
      if newest && (version <=> Version.parse(newest)) <= 0
        return [:refuse, "%s is not newer than the newest release %s" % [version.to_version_string, newest]]
      end
      [:release, version.to_version_string]
    end

    # Whether main, whose VERSION file reads +main_version+, still lags the
    # published +version+ and so needs the version-bump commit.
    def Release.main_lags?(main_version, version)
      (Version.parse(main_version.strip) <=> Version.parse(version)) < 0
    end

    # The versions RubyGems lists for the gem, read from the output of
    # `gem list --remote --exact --all schema-evolution-manager`, whose line
    # is `schema-evolution-manager (0.9.65, 0.9.64, ...)`.
    def Release.published_versions(gem_list_output)
      line = gem_list_output.lines.find { |l| l.start_with?("schema-evolution-manager (") }
      return [] if line.nil?
      line[/\((.*)\)/, 1].to_s.split(",").map { |v| v.strip.split(" ").first }.compact
    end

    # README.md with its install instructions pointing at +version+, or nil
    # when the README holds no `git checkout x.y.z` line to update.
    def Release.readme_with_version(text, version)
      found = false
      lines = text.lines.map do |l|
        if l.match(/git checkout \d+\.\d+\.\d+$/)
          found = true
          l.sub(/git checkout \d+\.\d+\.\d+$/, "git checkout %s" % version)
        else
          l
        end
      end
      found ? lines.join : nil
    end

    # Gemfile.lock pins the gem's own version twice: under PATH specs and
    # under CHECKSUMS. A release rewrites both, so the committed lockfile
    # always matches VERSION. nil when the lockfile names no version.
    def Release.gemfile_lock_with_version(text, version)
      pattern = /^(\s+schema-evolution-manager \()\d+\.\d+\.\d+(\))$/
      return nil unless text.match(pattern)
      text.gsub(pattern) { "%s%s%s" % [$1, version, $2] }
    end

    # The subject of the commit a release writes its version files under.
    # Two readers recognise the release's own bump by this subject, never by
    # the files it touches, so neither releases it as a version of its own:
    # devops' Publish_recovery.declares_released_version, read by the rollout
    # job (Sem_release.changed), and platform's
    # VersionDeclarations.declaredVersion, read by RolloutCreation off the
    # commit's recorded subject. Changing it changes both (ISS-86205).
    def Release.bump_subject(version)
      "autocommit: Update version to %s" % version
    end

    # The repository whose GitHub release at tag V carries V's assets.
    GITHUB_REPO = "mbryzek/schema-evolution-manager" unless defined?(GITHUB_REPO)

    # The checksum source a release publishes beside its tarball: one
    # `<sha256>  <name>` line per asset, the shape `shasum -a 256 -c` reads.
    SUMS_ASSET = "sha256sums.txt" unless defined?(SUMS_ASSET)

    # The source tarball a release publishes. It unpacks to
    # schema-evolution-manager-<version>/, the directory GitHub's own tag
    # archive unpacks to, so `ruby ./configure.rb --prefix P && ./install.rb`
    # inside it installs exactly what an install from the tag did.
    def Release.tarball_name(version)
      "schema-evolution-manager-%s.tar.gz" % version
    end

    def Release.tarball_root(version)
      "schema-evolution-manager-%s" % version
    end

    # Every asset a release at +version+ carries, tarball first.
    def Release.asset_names(version)
      [Release.tarball_name(version), SUMS_ASSET]
    end

    # The asset names on a release, read from the output of
    # `gh release view <tag> --json assets`.
    def Release.release_asset_names(gh_view_json)
      require 'json'
      (JSON.parse(gh_view_json)["assets"] || []).map { |a| a["name"] }.compact
    end

    # The assets of +version+ a release holding +present+ still lacks. One
    # already published is never uploaded again: an Inventory candidate
    # records its bytes' checksum, and a replaced asset would no longer
    # match it.
    def Release.missing_assets(version, present)
      Release.asset_names(version).reject { |n| present.include?(n) }
    end

    def Release.sums_line(name, sha256)
      "%s  %s\n" % [sha256, name]
    end

    # Writes the source tarball of +version+ into +out_dir+ from the files
    # +paths+ (relative to +root+, read as they are on disk), and the sums
    # file naming it; returns both paths, tarball first.
    #
    # The bytes depend on the files alone: entries sorted, owned by 0:0,
    # every timestamp +mtime+ (the released commit's time), so a rerun that
    # rebuilds the tarball to fill a release an interrupted run left
    # without its sums file writes the bytes already published.
    def Release.write_assets(root, paths, version, mtime, out_dir)
      require 'rubygems/package'
      require 'zlib'
      require 'digest'
      tarball = File.join(out_dir, Release.tarball_name(version))
      prefix = Release.tarball_root(version)
      File.open(tarball, "wb") do |file|
        gz = Zlib::GzipWriter.new(file, Zlib::BEST_COMPRESSION)
        gz.mtime = mtime
        paths.sort.each do |rel|
          path = File.join(root, rel)
          Preconditions.check_state(File.file?(path) && !File.symlink?(path), "%s is not a regular file" % rel)
          mode = File.executable?(path) ? 0755 : 0644
          Release.write_tar_entry(gz, "%s/%s" % [prefix, rel], mode, File.binread(path), mtime)
        end
        gz.write("\0" * 1024)
        gz.finish
      end
      sums = File.join(out_dir, SUMS_ASSET)
      File.open(sums, "w") do |out|
        out << Release.sums_line(Release.tarball_name(version), Digest::SHA256.file(tarball).hexdigest)
      end
      [tarball, sums]
    end

    # One ustar entry with every header field fixed (TarWriter stamps the
    # current time). A name past ustar's 100 bytes goes in its prefix field,
    # split at a slash.
    def Release.write_tar_entry(io, name, mode, data, mtime)
      prefix = ""
      if name.bytesize > 100
        cut = name.rindex("/", 155)
        Preconditions.check_state(!cut.nil?, "%s is too long for a tar entry" % name)
        prefix, name = name[0...cut], name[(cut + 1)..-1]
        Preconditions.check_state(name.bytesize <= 100 && prefix.bytesize <= 155, "%s/%s is too long for a tar entry" % [prefix, name])
      end
      header = Gem::Package::TarHeader.new(:name => name, :prefix => prefix, :mode => mode,
                                           :size => data.bytesize, :mtime => mtime, :uid => 0, :gid => 0,
                                           :uname => "", :gname => "", :typeflag => "0")
      io.write(header.to_s)
      io.write(data)
      io.write("\0" * ((512 - (data.bytesize % 512)) % 512))
    end

    def Release.sem_version_source(version)
      "# File automatically created and updated by util/create-release.rb\n" +
        "module SchemaEvolutionManager\n\n" +
        "module SemVersion\n\n" +
        "VERSION ||= '%s'\n\n" % version +
        "end\n\n" +
        "end\n"
    end

  end

end
