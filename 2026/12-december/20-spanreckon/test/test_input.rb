# frozen_string_literal: true

require_relative 'helper'

class TestConfig < Minitest::Test
  include TestHelper
  E = Spanreckon::ConfigError

  def bad(text, pattern)
    err = assert_raises(E) { small_cfg(text) }
    assert_match pattern, err.message
  end

  def test_example_and_defaults_load
    cfg = Spanreckon::Config.load(File.join(EXAMPLES, 'riverbend.ini'))
    assert_equal 5, cfg.details.size
    assert_equal %w[visual mt ut], small_cfg.methods.keys
    assert_equal 61, small_cfg.model['nodes']
  end

  def test_rejects_bad_values
    bad(SMALL.sub('age_years = 30', 'age_years = 1e400'), /outside|number/)
    bad(SMALL.sub('age_years = 30', 'age_years = NaN'), /must be a number/)
    bad(SMALL.sub('age_years = 30', 'age_years = 30.5'), /whole/)
    bad(SMALL.sub('design_life_years = 70', 'design_life_years = 20'), /exceed/)
    bad(SMALL.sub('category = 56', 'category = 57'), /detail category/)
    bad(SMALL.sub('critical_depth_mm = 10', 'critical_depth_mm = 15'), /0.6 x thickness/)
    bad(SMALL.sub('scf = 1.3', 'scf = -1'), /outside/)
    bad(SMALL.sub('annual_factor = 0.7', "annual_factor = 0.7\nsurprise = 1"), /unknown key/)
    bad("#{SMALL}\n[detail hot]\ngauge = g1\ncategory = 56\nthickness_mm = 20\ncritical_depth_mm = 10\n", /twice/)
    bad(SMALL.sub('[detail hot]', '[detail h<o>t]'), /must be 1-32/)
    bad(SMALL.sub('[bridge]', '[shell]'), /unknown section/)
    bad("x = 1\n#{SMALL}", /outside any/)
    bad(SMALL.sub('nodes = 61', 'nodes = 100000'), /outside/)
  end

  def test_rejects_bad_inspections
    bad(SMALL.sub('22:visual:none', '22:xray:none'), /unknown inspection method/)
    bad(SMALL.sub('22:visual:none', '45:visual:none'), /future|increasing/)
    bad(SMALL.sub('22:visual:none', '22:visual:-1'), /should look like/)
    bad(SMALL.sub('22:visual:none, 27:mt:none', '27:mt:none, 22:visual:none'), /increasing/)
    bad(SMALL.sub('22:visual:none', '22;rm -rf'), /should look like/)
    many = (1..29).map { |y| "#{y}:mt:none" }.join(', ') * 3
    bad(SMALL.sub('22:visual:none, 27:mt:none', many), /at most|increasing/)
  end

  def test_rejects_unsafe_record_paths
    bad(SMALL.sub('file = strain.csv', 'file = /etc/passwd'), /relative/)
    bad(SMALL.sub('file = strain.csv', 'file = ../../etc/passwd'), /\.\./)
    bad(SMALL.sub('file = strain.csv', 'file = a;b.csv'), /unsafe/)
    link = File.join(DIR, 'link.csv')
    File.symlink(File.join(DIR, 'strain.csv'), link) unless File.symlink?(link)
    cfg = small_cfg(SMALL.sub('file = strain.csv', 'file = link.csv'))
    assert_raises(E) { Spanreckon::Engine.new(cfg) }
    Dir.mkdir(File.join(DIR, 'adir.csv')) unless File.directory?(File.join(DIR, 'adir.csv'))
    assert_raises(E) { Spanreckon::Engine.new(small_cfg(SMALL.sub('file = strain.csv', 'file = adir.csv'))) }
    assert_raises(E) { Spanreckon::Config.load("x\0y") }
  end

  def test_oversized_and_overlong
    bad("#{'#' * 2500}\n#{SMALL}", /longer than/)
    bad("#\n" * 6000, /more than/)
    big = File.join(DIR, 'big.ini')
    File.write(big, 'x' * 1_100_000)
    assert_raises(E) { Spanreckon::Config.load(big) }
  end

  def test_fuzzed_configs_never_crash
    rng = Random.new(11)
    chars = "[]=:,.#;-_ \n\t0123456789abcdefgx\u00e9\0".chars
    600.times do
      t = SMALL.dup
      rng.rand(1..6).times do
        pos = rng.rand(t.size)
        case rng.rand(3)
        when 0 then t[pos] = chars.sample(random: rng)
        when 1 then t.insert(pos, chars.sample(random: rng) * rng.rand(1..4))
        else t.slice!(pos, rng.rand(1..5))
        end
      end
      begin
        small_cfg(t)
      rescue E
        nil
      end
    end
    pass
  end
end

class TestRecord < Minitest::Test
  E = Spanreckon::ConfigError
  GOOD = "time_s,g1\n#{(0...200).map { |i| "#{i * 0.1},#{(10 * Math.sin(i / 5.0)).round(2)}" }.join("\n")}\n".freeze

  def test_parses_good_record
    r = Spanreckon::Record.new(GOOD)
    assert_equal ['g1'], r.gauge_names
    assert_in_delta 20.0, r.duration_s, 1e-9
  end

  def test_rejects_bad_records
    assert_raises(E) { Spanreckon::Record.new("t,g1\n1,2\n") }
    assert_raises(E) { Spanreckon::Record.new(GOOD.sub('time_s,g1', 'time_s,=cmd()')) }
    assert_raises(E) { Spanreckon::Record.new(GOOD.sub("\n0.1,", "\n0.0,")) }
    assert_raises(E) { Spanreckon::Record.new(GOOD.sub("\n0.5,", "\n0.5,9999999,")) }
    assert_raises(E) { Spanreckon::Record.new(GOOD.sub("\n0.5,", "\n0.5,abc")) }
    assert_raises(E) { Spanreckon::Record.new(GOOD.sub(/\n0\.2,[^\n]*/, "\n0.2,8000")) }
    assert_raises(E) { Spanreckon::Record.new("time_s,g1\n0,1\n") }
    assert_raises(E) { Spanreckon::Record.new("time_s,#{(1..20).map { |i| "g#{i}" }.join(',')}\n") }
  end

  def test_fuzzed_records_never_crash
    rng = Random.new(5)
    chars = "0123456789.,-e\nabc \"=".chars
    400.times do
      t = GOOD.dup
      rng.rand(1..5).times { t[rng.rand(t.size)] = chars.sample(random: rng) }
      begin
        Spanreckon::Record.new(t)
      rescue E
        nil
      end
    end
    pass
  end
end

class TestCLI < Minitest::Test
  include TestHelper

  def run_cli(*args)
    out = StringIO.new
    err = StringIO.new
    code = Spanreckon::CLI.new(out: out, err: err).run(args)
    [code, out.string, err.string]
  end

  def small_file
    path = File.join(DIR, 'small.ini')
    File.write(path, SMALL)
    path
  end

  def test_help_and_errors
    assert_equal 0, run_cli('help')[0]
    assert_equal 2, run_cli('explode')[0]
    assert_equal 2, run_cli('check')[0]
    assert_equal 2, run_cli('check', small_file, '--particles', '9')[0]
    assert_equal 2, run_cli('check', small_file, '--bogus')[0]
    assert_equal 2, run_cli('check', '/nonexistent/x.ini')[0]
  end

  def test_check_spectrum_life
    code, out, = run_cli('check', small_file)
    assert_equal 0, code
    assert_includes out, 'All inputs valid'
    assert_includes run_cli('spectrum', small_file)[1], 'EN 1993-1-9'
    assert_includes run_cli('life', small_file)[1], 'Annual probability'
  end

  def test_report_is_escaped_and_locked_down
    text = SMALL.sub('name = Test span', 'name = <script>alert(1)</script>')
    ini = File.join(DIR, 'evil.ini')
    File.write(ini, text)
    html = File.join(DIR, 'r.html')
    code, = run_cli('report', ini, '-o', html, '--particles', '100', '--samples', '50')
    assert_equal 0, code
    page = File.read(html, encoding: 'UTF-8')
    refute_includes page, '<script'
    assert_includes page, '&lt;script&gt;'
    style = page[/<style>(.*?)<\/style>/m, 1]
    hash = [Digest::SHA256.digest(style)].pack('m0')
    assert_includes page, "style-src 'sha256-#{hash}'"
    refute_match(/ style="/, page)
    refute_match(/https?:/, page.gsub('http-equiv', ''))
  end

  def test_refuses_to_write_through_symlinks
    target = File.join(DIR, 'victim.txt')
    File.write(target, 'keep')
    link = File.join(DIR, 'out.csv')
    File.symlink(target, link) unless File.symlink?(link)
    code, _, err = run_cli('synth', '-o', link, '--minutes', '1')
    assert_equal 2, code
    assert_match(/symbolic link/, err)
    assert_equal 'keep', File.read(target)
  end
end
