# encoding: UTF-8
# frozen_string_literal: true

begin
  require 'zlib'
rescue LoadError
  nil # then a file is checked less closely
end
require 'tmpdir'

module SiteSurveyTools
  # Installs a newer version from a file that was downloaded. The new version
  # works after SketchUp is restarted; until then the old one goes on.
  module Update
    ROOT = 'site_survey_tools.rb'
    MAIN = 'site_survey_tools/main.rb'
    MOST = 50_000_000 # bytes; a real one is far below this
    BROKEN = 'That file is damaged or was not downloaded completely. Download it again.'

    module_function

    def start
      return if @busy # the button was pressed twice
      @busy = true
      path = UI.openpanel('Choose the new Site Survey Tools file', folder, 'Site Survey Tools|*.rbz;*.zip||')
      path ? install(path.to_s) : nil
    rescue ArgumentError => e
      UI.messagebox(e.message)
    ensure
      @busy = false
    end

    # Where the last one came from, or where downloads usually go.
    def folder
      last = Sketchup.read_default('SiteSurveyTools', 'update_folder', '').to_s
      [last, File.join(Dir.home, 'Downloads')].find { |d| !d.empty? && File.directory?(d) } || ''
    rescue StandardError
      ''
    end

    def install(path)
      version = version_in(path)
      return unless agreed?(version)
      Sketchup.write_default('SiteSurveyTools', 'update_folder', File.dirname(path))
      model = Sketchup.active_model
      model.select_tool(nil) if model
      hand_over(path)
      Dialog.version_changed
      UI.messagebox("Version #{version} is installed.\n\nRestart SketchUp to use it: save your model, close every SketchUp window and open it again. Until then you go on with #{VERSION}.")
    rescue Interrupt # No, to the question of SketchUp itself
      nil
    end

    def agreed?(version)
      question = case compare(version, VERSION)
                 when 1 then return true
                 when 0 then "Version #{version} is what you have already. Install it again?"
                 else "That file is version #{version}, which is older than the #{VERSION} you have. Go back to it?"
                 end
      UI.messagebox(question, MB_YESNO) == IDYES
    end

    # SketchUp only takes files named .rbz; some browsers save them as .zip.
    def hand_over(path)
      return give(path) if path =~ /\.rbz\z/i
      Dir.mktmpdir do |dir|
        copy = File.join(dir, 'site_survey_tools.rbz')
        File.binwrite(copy, File.binread(path))
        give(copy)
      end
    end

    def give(path)
      Sketchup.install_from_archive(path)
    rescue StandardError => e
      raise ArgumentError, "SketchUp could not install that file (#{e.message}). Use Extensions > Extension Manager > Install Extension instead, then restart SketchUp."
    end

    # The version of a file, or an ArgumentError that says what is wrong with it.
    def version_in(path)
      raise ArgumentError, 'Choose the file that ends in .rbz' unless path =~ /\.(rbz|zip)\z/i
      raise ArgumentError, BROKEN unless File.file?(path) && File.size(path).between?(100, MOST)
      files = contents(File.binread(path))
      raise ArgumentError, 'That is not a file of Site Survey Tools. Look for one named like site_survey_tools_4.2.0.rbz.' unless files.key?(ROOT) && files.key?(MAIN)
      found = version_of(files[ROOT])
      raise ArgumentError, BROKEN unless found
      found
    rescue SystemCallError, IOError
      raise ArgumentError, 'That file cannot be read. Copy it to your computer first, then choose it there.'
    end

    def version_of(text)
      text.to_s.dup.force_encoding('UTF-8').scrub[/^\s*VERSION = '(\d+(?:\.\d+)+)'/, 1]
    end

    # What is in a zip file: { name => bytes }. Everything is unpacked in memory, so
    # that a file with a part missing is found before anything is replaced.
    def contents(data)
      tail = data.rindex("PK\x05\x06".b)
      raise ArgumentError, BROKEN unless data[0, 2] == 'PK' && tail && data.size >= tail + 22
      count, _size, at = data[tail + 10, 10].unpack('vVV')
      raise ArgumentError, BROKEN if count > 5000
      count.times.each_with_object({}) do |_, files|
        raise ArgumentError, BROKEN unless data[at, 4] == "PK\x01\x02".b
        way, crc, packed, full, name, extra, note, start = data[at + 10, 36].unpack('vx4VVVvvvx8V')
        title = data[at + 46, name].to_s.tr('\\', '/')
        files[title.dup.force_encoding('UTF-8')] = unpack(data, start, way, packed, full, crc)
        at += 46 + name + extra + note
      end
    rescue NoMethodError, TypeError, RangeError # numbers that point outside the file
      raise ArgumentError, BROKEN
    end

    def unpack(data, start, way, packed, full, crc)
      raise ArgumentError, BROKEN if full > MOST || data[start, 4] != "PK\x03\x04".b
      name, extra = data[start + 26, 4].unpack('vv')
      part = data[start + 30 + name + extra, packed]
      raise ArgumentError, BROKEN unless part && part.bytesize == packed
      return part unless defined?(Zlib)
      part = Zlib::Inflate.new(-Zlib::MAX_WBITS).inflate(part) if way == 8
      raise ArgumentError, BROKEN unless part.bytesize == full && Zlib.crc32(part) == crc
      part
    rescue StandardError # unpacking has its own kinds of error
      raise ArgumentError, BROKEN
    end

    # -1, 0 or 1. As numbers: 4.10 is newer than 4.9.
    def compare(one, other)
      a, b = [one, other].map { |v| v.split('.').map(&:to_i) }
      size = [a.size, b.size].max
      a, b = [a, b].map { |v| v + [0] * (size - v.size) }
      a <=> b
    end

    # The version that was installed but is not running yet, or nil.
    def waiting
      installed = version_of(File.binread(File.join(File.dirname(PATH), ROOT)))
      installed && installed != VERSION ? installed : nil
    rescue SystemCallError, IOError
      nil
    end
  end
end
