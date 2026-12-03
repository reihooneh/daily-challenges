# frozen_string_literal: true

require_relative 'helper'

class TestConfig < Minitest::Test
  include TestHelper
  C = Ladlewise::Config
  E = Ladlewise::ConfigError

  def test_defaults_and_examples_load
    assert_in_delta 8.0, C.parse('')['room']['volume_m3']
    Dir[File.join(EXAMPLES, '*.ini')].each { |f| C.load(f) }
  end

  def test_ladles_are_parsed_and_sorted
    c = C.parse("[session]\nladles = 7:100, 2 : 250\n")
    assert_equal [[2.0, 250.0], [7.0, 100.0]], c['session']['ladles']
    assert_equal [], C.parse("[session]\nladles = none\n")['session']['ladles']
  end

  def test_rejects_unknown_and_duplicate_keys
    assert_raises(E) { C.parse("[room]\nvolume = 8\n") }
    assert_raises(E) { C.parse("[kitchen]\n") }
    assert_raises(E) { C.parse("[room]\nach = 1\nach = 2\n") }
    assert_raises(E) { C.parse("ach = 2\n") }
    assert_raises(E) { C.parse("[room]\njust words\n") }
  end

  def test_rejects_bad_numbers
    ['NaN', 'Infinity', '1e999', '0x10', '1_000', '', '8;', '`id`', "system('id')", '#{1}'].each do |v|
      assert_raises(E, v) { C.parse("[room]\nvolume_m3 = #{v}\n") }
    end
    assert_raises(E) { C.parse("[room]\nvolume_m3 = 0.1\n") }
    assert_raises(E) { C.parse("[room]\nvolume_m3 = 1000\n") }
    assert_raises(E) { C.parse("[heater]\nsetpoint_c = -5\n") }
  end

  def test_rejects_bad_ladles
    assert_raises(E) { C.parse("[session]\nladles = 2-250\n") }
    assert_raises(E) { C.parse("[session]\nladles = 2:0\n") }
    assert_raises(E) { C.parse("[session]\nladles = 2:5000\n") }
    assert_raises(E) { C.parse("[session]\nduration_min = 5\nladles = 9:100\n") }
    many = (1..21).map { |i| "#{i * 0.1}:10" }.join(', ')
    assert_raises(E) { C.parse("[session]\nladles = #{many}\n") }
  end

  def test_rejects_hostile_text
    assert_raises(E) { C.parse("[room]\nach = 2\x00\n") }
    assert_raises(E) { C.parse("[room]\nach = #{'1' * 400}\n") }
    assert_raises(E) { C.parse("\n" * 500) }
    assert_raises(E) { C.parse('x' * (70 * 1024)) }
    assert_raises(E) { C.parse("[room]\nach = \xff\xfe\n".b) }
  end

  def test_cross_checks
    assert_raises(E) { C.parse("[plan]\nfelt_lo = 300\nfelt_hi = 200\n") }
    assert_raises(E) { C.parse("[room]\nceiling_m = 1.9\n[bather]\nbench_m = 1.5\nheight_m = 2.0\n") }
  end

  def test_with_is_range_checked
    c = C.parse('')
    assert_in_delta 9.0, c.with(%w[heater power_kw] => 9.0)['heater']['power_kw']
    assert_raises(E) { c.with(%w[heater power_kw] => 900.0) }
    assert_raises(E) { c.with(%w[heater turbo] => 1.0) }
    assert_raises(E) { c.with(%w[session ladles] => [[1.0, 1e6]]) }
    assert c['room'].frozen?
  end

  def test_load_refuses_odd_files
    Dir.mktmpdir do |d|
      assert_raises(E) { C.load(File.join(d, 'missing.ini')) }
      assert_raises(E) { C.load(d) }
      real = File.join(d, 'real.ini')
      File.write(real, "[room]\nach = 2\n")
      link = File.join(d, 'link.ini')
      File.symlink(real, link)
      assert_raises(E) { C.load(link) }
      big = File.join(d, 'big.ini')
      File.write(big, '#' * (65 * 1024))
      assert_raises(E) { C.load(big) }
      assert_in_delta 2.0, C.load(real)['room']['ach']
    end
  end
end

class TestCLI < Minitest::Test
  include TestHelper

  def run_cli(*args)
    out = StringIO.new
    err = StringIO.new
    code = Ladlewise::CLI.new(out: out, err: err).run(args)
    [code, out.string, err.string]
  end

  def test_check_and_simulate
    code, out, = run_cli('check', File.join(EXAMPLES, 'home-sauna.ini'))
    assert_equal 0, code
    assert_includes out, 'configuration is valid'
    code, out, = run_cli('simulate', File.join(EXAMPLES, 'home-sauna.ini'), '--every', '120')
    assert_equal 0, code
    assert_includes out, '◆ 150 ml on the stones'
    assert_includes out, 'Energy books balance'
  end

  def test_svg_output_is_wellformed_and_escaped
    Dir.mktmpdir do |d|
      path = File.join(d, 'chart.svg')
      code, = run_cli('simulate', File.join(EXAMPLES, 'home-sauna.ini'), '--svg', path)
      assert_equal 0, code
      svg = File.read(path, encoding: 'UTF-8')
      assert svg.start_with?('<svg')
      assert svg.end_with?('</svg>')
      refute_match(/<script/i, svg)
      assert_equal '&lt;b&gt; &amp; &quot;', Ladlewise::Render.esc('<b> & "')
    end
  end

  def test_svg_path_safety
    Dir.mktmpdir do |d|
      cfg = File.join(EXAMPLES, 'home-sauna.ini')
      target = File.join(d, 'secret.txt')
      File.write(target, 'keep me')
      link = File.join(d, 'out.svg')
      File.symlink(target, link)
      code, _, err = run_cli('simulate', cfg, '--svg', link)
      assert_equal 1, code
      assert_includes err, 'not a regular file'
      assert_equal 'keep me', File.read(target)
      code, = run_cli('simulate', cfg, '--svg', File.join(d, 'x.txt'))
      assert_equal 2, code
      code, = run_cli('simulate', cfg, '--svg', File.join(d, 'nodir', 'x.svg'))
      assert_equal 1, code
    end
  end

  def test_bad_arguments
    assert_equal 2, run_cli[0]
    assert_equal 2, run_cli('explode')[0]
    assert_equal 2, run_cli('plan', 'a.ini', '--evals', '1')[0]
    assert_equal 2, run_cli('plan', 'a.ini', '--evals', '-5')[0]
    assert_equal 2, run_cli('plan', 'a.ini', '--frobnicate', '1')[0]
    assert_equal 2, run_cli('plan', 'a.ini', '--seed')[0]
    assert_equal 2, run_cli('sensitivity', 'a.ini', '--output', 'mood')[0]
    assert_equal 2, run_cli('simulate', 'a.ini', 'b.ini')[0]
    assert_equal 1, run_cli('simulate', '/definitely/not/here.ini')[0]
    assert_equal 2, run_cli(*(['check'] + ['x'] * 40))[0]
  end

  def test_budget_is_respected
    code, _, err = run_cli('sensitivity', File.join(EXAMPLES, 'home-sauna.ini'), '--budget', '1', '--n', '256')
    assert_equal 1, code
    assert_includes err, 'time budget'
  end

  def test_size_and_spread_commands
    code, out, = run_cli('size', File.join(EXAMPLES, 'cold-cabin.ini'))
    assert_equal 0, code
    assert_match(/Smallest heater .* kW/, out)
    code, out, = run_cli('spread', File.join(EXAMPLES, 'home-sauna.ini'), '--runs', '6')
    assert_equal 0, code
    assert_includes out, 'peak core'
  end
end
