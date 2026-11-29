require File.expand_path('../../init.rb', __dir__)
load File.expand_path('../../../util/release.rb', __dir__)

describe SchemaEvolutionManager::Release do

  Release = SchemaEvolutionManager::Release unless defined?(Release)

  describe "parse_args" do

    it "defaults to asking, with no version" do
      Release.parse_args([]).should == { :apply => false, :version => nil }
    end

    it "reads --apply and --version" do
      Release.parse_args(["--apply", "--version", "0.10.0"]).should == { :apply => true, :version => "0.10.0" }
    end

    it "refuses an unknown argument" do
      expect { Release.parse_args(["--yes"]) }.to raise_error(/Unknown argument\[--yes\]/)
    end

    it "refuses --version with no value" do
      expect { Release.parse_args(["--version"]) }.to raise_error(/--version needs a value/)
    end

  end

  describe "decide" do

    TAGS = ["0.9.60", "0.9.61", "0.9.62", "not-a-release"] unless defined?(TAGS)

    it "releases the next micro version of an untagged head" do
      Release.decide("0.9.62", [], TAGS).should == [:release, "0.9.63"]
    end

    it "treats a head that carries a release tag as released" do
      Release.decide("0.9.62", ["0.9.62"], TAGS).should == [:already, "0.9.62"]
    end

    it "ignores a non-release tag on head" do
      Release.decide("0.9.62", ["not-a-release"], TAGS).should == [:release, "0.9.63"]
    end

    it "releases a requested version newer than every release" do
      Release.decide("0.9.62", [], TAGS, "0.10.0").should == [:release, "0.10.0"]
    end

    it "refuses a version already released" do
      Release.decide("0.9.61", [], TAGS).should == [:refuse, "0.9.62 is already released"]
    end

    it "refuses a version older than the newest release" do
      Release.decide("0.9.62", [], TAGS + ["0.9.70"]).should == [:refuse, "0.9.63 is not newer than the newest release 0.9.70"]
    end

    it "refuses a requested version that is not x.y.z" do
      Release.decide("0.9.62", [], TAGS, "1.0").should == [:refuse, "1.0 is not a release version (x.y.z)"]
    end

    it "publishes a head tagged with the requested version" do
      Release.decide("0.9.61", ["0.9.62"], TAGS, "0.9.62").should == [:publish, "0.9.62"]
    end

    it "refuses a requested version the tagged head does not carry" do
      Release.decide("0.9.61", ["0.9.62"], TAGS, "0.9.63").should == [:refuse, "HEAD is tagged 0.9.62, not the requested 0.9.63"]
    end

  end

  describe "main_lags?" do

    it "is true while main's VERSION is older than the version" do
      Release.main_lags?("0.9.61\n", "0.9.62").should == true
    end

    it "is false once main is at or past the version" do
      Release.main_lags?("0.9.62\n", "0.9.62").should == false
      Release.main_lags?("0.10.0", "0.9.62").should == false
    end

  end

  describe "published_versions" do

    it "reads the versions gem list prints" do
      Release.published_versions("\n*** REMOTE GEMS ***\n\nschema-evolution-manager (0.9.65, 0.9.64 ruby, 0.9.63)\n").should == ["0.9.65", "0.9.64", "0.9.63"]
    end

    it "is empty when the gem is not listed" do
      Release.published_versions("\n*** REMOTE GEMS ***\n\n").should == []
    end

  end

  describe "readme_with_version" do

    it "points the install instructions at the version" do
      text = "Install:\n\n    git checkout 0.9.62\n    ./configure.rb\n"
      Release.readme_with_version(text, "0.9.63").should == "Install:\n\n    git checkout 0.9.63\n    ./configure.rb\n"
    end

    it "is nil for a README with no checkout line" do
      Release.readme_with_version("nothing here\n", "0.9.63").should be_nil
    end

    it "updates the repository's own README" do
      text = IO.read(File.expand_path('../../../README.md', __dir__))
      Release.readme_with_version(text, "99.0.0").should include("git checkout 99.0.0")
    end

  end

  describe "gemfile_lock_with_version" do

    it "rewrites the gem's own version under PATH and CHECKSUMS" do
      text = "PATH\n  remote: .\n  specs:\n    schema-evolution-manager (0.9.75)\n\nCHECKSUMS\n  schema-evolution-manager (0.9.75)\n"
      Release.gemfile_lock_with_version(text, "0.9.76").should == "PATH\n  remote: .\n  specs:\n    schema-evolution-manager (0.9.76)\n\nCHECKSUMS\n  schema-evolution-manager (0.9.76)\n"
    end

    it "is nil for a lockfile that names no version of the gem" do
      Release.gemfile_lock_with_version("GEM\n  specs:\n", "0.9.76").should be_nil
    end

    it "matches the repository's own lockfile at its VERSION" do
      root = File.expand_path('../../..', __dir__)
      lock = IO.read(File.join(root, "Gemfile.lock"))
      version = IO.read(File.join(root, "VERSION")).strip
      lock.should include("schema-evolution-manager (%s)" % version)
      Release.gemfile_lock_with_version(lock, "99.0.0").scan("(99.0.0)").size.should == 2
    end

  end

  describe "BUILD_SCRIPT" do

    it "names an executable script the tree has" do
      path = File.expand_path(File.join('../../..', Release::BUILD_SCRIPT), __dir__)
      File.file?(path).should be(true), "util/create-release.rb runs %s, which the tree does not have" % Release::BUILD_SCRIPT
      File.executable?(path).should be(true), "util/create-release.rb runs %s, which is not executable" % Release::BUILD_SCRIPT
    end

  end

  describe "sem_version_source" do

    it "matches the shape of the checked-in sem_version.rb" do
      path = File.expand_path('../../../lib/schema-evolution-manager/sem_version.rb', __dir__)
      checked_in = IO.read(path)
      version = checked_in[/VERSION \|\|= '([^']+)'/, 1]
      Release.sem_version_source(version).should == checked_in
    end

  end

  describe "release assets" do

    it "names the tarball and the sums file a release carries" do
      Release.tarball_name("0.10.18").should == "schema-evolution-manager-0.10.18.tar.gz"
      Release.asset_names("0.10.18").should == ["schema-evolution-manager-0.10.18.tar.gz", "sha256sums.txt"]
    end

    it "reads the asset names gh release view prints" do
      json = '{"assets":[{"name":"sha256sums.txt","size":90},{"name":"schema-evolution-manager-0.10.18.tar.gz","size":4}]}'
      Release.release_asset_names(json).should == ["sha256sums.txt", "schema-evolution-manager-0.10.18.tar.gz"]
      Release.release_asset_names('{"assets":[]}').should == []
    end

    it "uploads only the assets a release lacks" do
      Release.missing_assets("0.10.18", []).should == Release.asset_names("0.10.18")
      Release.missing_assets("0.10.18", ["schema-evolution-manager-0.10.18.tar.gz"]).should == ["sha256sums.txt"]
      Release.missing_assets("0.10.18", Release.asset_names("0.10.18") + ["other"]).should == []
    end

    it "writes a sums line shasum -c reads" do
      Release.sums_line("a.tar.gz", "ab" * 32).should == "%s  a.tar.gz\n" % ("ab" * 32)
    end

    describe "write_assets" do

      require 'tmpdir'
      require 'digest'

      def with_tree
        Dir.mktmpdir("sem-assets-spec-") do |dir|
          root = File.join(dir, "root")
          FileUtils.mkdir_p(File.join(root, "bin"))
          File.write(File.join(root, "VERSION"), "0.10.18\n")
          File.write(File.join(root, "bin", "sem-apply"), "#!/usr/bin/env ruby\n")
          File.chmod(0755, File.join(root, "bin", "sem-apply"))
          yield dir, root
        end
      end

      it "packs the files under the version directory, executables kept executable" do
        with_tree do |dir, root|
          out = File.join(dir, "out1")
          FileUtils.mkdir_p(out)
          tarball, sums = Release.write_assets(root, ["VERSION", "bin/sem-apply"], "0.10.18", 1_700_000_000, out)
          File.basename(tarball).should == "schema-evolution-manager-0.10.18.tar.gz"
          listing = `tar -tvzf #{tarball}`
          $?.success?.should be(true)
          names = `tar -tzf #{tarball}`.split("\n")
          names.should == ["schema-evolution-manager-0.10.18/VERSION", "schema-evolution-manager-0.10.18/bin/sem-apply"]
          listing.lines.find { |l| l.include?("bin/sem-apply") }.should start_with("-rwxr-xr-x")
          listing.lines.find { |l| l.include?("VERSION") }.should start_with("-rw-r--r--")
          extracted = File.join(dir, "x")
          FileUtils.mkdir_p(extracted)
          system("tar", "-xzf", tarball, "-C", extracted).should be(true)
          File.read(File.join(extracted, "schema-evolution-manager-0.10.18", "VERSION")).should == "0.10.18\n"
          File.read(sums).should == Release.sums_line(File.basename(tarball), Digest::SHA256.file(tarball).hexdigest)
        end
      end

      it "writes the same bytes on a rerun" do
        with_tree do |dir, root|
          first, second = ["out1", "out2"].map do |o|
            out = File.join(dir, o)
            FileUtils.mkdir_p(out)
            Release.write_assets(root, ["bin/sem-apply", "VERSION"], "0.10.18", 1_700_000_000, out)
          end
          File.binread(first[0]).should == File.binread(second[0])
          File.read(first[1]).should == File.read(second[1])
        end
      end

      it "installs from the repository's own tarball with configure.rb and install.rb" do
        repo = File.expand_path('../../..', __dir__)
        paths = `git -C #{repo} ls-files -z`.split("\0").reject(&:empty?)
        version = IO.read(File.join(repo, "VERSION")).strip
        Dir.mktmpdir("sem-assets-install-") do |dir|
          tarball, _ = Release.write_assets(repo, paths, version, 1_700_000_000, dir)
          system("tar", "-xzf", tarball, "-C", dir).should be(true)
          src = File.join(dir, Release.tarball_root(version))
          prefix = File.join(dir, "prefix")
          Dir.chdir(src) do
            system("ruby", "./configure.rb", "--prefix", prefix, :out => File::NULL).should be(true)
            system("./install.rb", :out => File::NULL).should be(true)
          end
          `#{File.join(prefix, "bin", "sem-apply")} --version`.should include(version)
        end
      end

    end

  end

  describe "bump_subject" do

    # devops' Publish_recovery.declares_released_version and platform's
    # VersionDeclarations.declaredVersion recognise exactly this (ISS-86205).
    it "is the subject both readers recognise as the release's own bump" do
      Release.bump_subject("0.9.61").should == "autocommit: Update version to 0.9.61"
    end

  end

end
