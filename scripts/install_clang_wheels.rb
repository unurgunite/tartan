#!/usr/bin/env ruby
# frozen_string_literal: true

# Installs the pinned clang-format and clang-tidy binaries from their published
# wheels, without needing Python. The versions come from .c-tooling-versions.

require 'English'
require 'fileutils'
require 'json'
require 'net/http'
require 'pathname'
require 'rbconfig'
require 'uri'

NAME = 'install_clang_wheels.rb'

define_method(:fail_install, lambda do |message|
  warn "#{NAME}: #{message}"
  exit 2
end)

define_method(:platform_tag, lambda do
  host = RbConfig::CONFIG['host_os']
  arch = RbConfig::CONFIG['host_cpu']
  if host =~ /darwin/
    arch =~ /arm|aarch64/ ? 'macosx_11_0_arm64' : 'macosx_10_9_x86_64'
  elsif host =~ /linux/
    linux_tag(arch)
  else
    fail_install("no published wheels for #{host}")
  end
end)

define_method(:linux_tag, lambda do |arch|
  return 'manylinux_2_17_x86_64' if arch =~ /x86_64|x64/
  return 'manylinux_2_17_aarch64' if arch =~ /aarch64|arm64/

  fail_install("no published wheels for Linux #{arch}")
end)

define_method(:http_get, lambda do |uri|
  Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
    http.request(Net::HTTP::Get.new(uri))
  end
end)

define_method(:fetch, lambda do |uri_string, redirects = 5|
  raise "too many redirects for #{uri_string}" if redirects.zero?

  uri = URI(uri_string)
  response = http_get(uri)
  return fetch(response['location'], redirects - 1) if response.is_a?(Net::HTTPRedirection)
  raise "GET #{uri_string} failed with #{response.code}" unless response.is_a?(Net::HTTPSuccess)

  response.body
end)

define_method(:download, lambda do |uri_string, dest|
  File.binwrite(dest, fetch(uri_string))
end)

define_method(:wheel_url, lambda do |project, version, tag|
  payload = JSON.parse(fetch("https://pypi.org/pypi/#{project}/#{version}/json"))
  entry = payload['urls'].find do |candidate|
    name = candidate['filename']
    name.end_with?('.whl') && name.include?(tag)
  end
  fail_install("no #{project} #{version} wheel for #{tag}") if entry.nil?

  entry['url']
end)

define_method(:unzip_listing, lambda do |wheel|
  listing = IO.popen(['unzip', '-Z1', wheel.to_s], err: File::NULL, &:read)
  fail_install("unzip failed on #{wheel}") unless $CHILD_STATUS.success?

  listing.lines.map(&:strip)
end)

define_method(:entry_for, lambda do |wheel, tool|
  entry = unzip_listing(wheel).find { |path| path.end_with?("data/bin/#{tool}") }
  fail_install("#{wheel} has no #{tool} binary") if entry.nil?

  entry
end)

define_method(:version_of, lambda do |path|
  return nil unless File.executable?(path)

  output = IO.popen([path.to_s, '--version'], err: %i[child out], &:read)
  output[/version\s+([0-9]+(?:\.[0-9]+)+)/i, 1]
rescue SystemCallError
  nil
end)

define_method(:data_lib_pattern, lambda do |wheel|
  data_lib = unzip_listing(wheel).find { |path| path.include?('/data/lib/') }
  return nil if data_lib.nil?

  "#{data_lib.split('/data/lib/').first}/data/lib/*"
end)

define_method(:unpack_data_libs, lambda do |prefix, wheel, pattern|
  unpack = prefix.join('src', 'unpack')
  FileUtils.rm_rf(unpack.to_s)
  FileUtils.mkdir_p(unpack.to_s)
  ok = system('unzip', '-q', wheel.to_s, pattern, '-d', unpack.to_s)
  fail_install("unzip failed on #{wheel} for data/lib") unless ok
  unpack
end)

define_method(:reset_lib_dir, lambda do |prefix|
  lib = prefix.join('lib')
  FileUtils.rm_rf(lib.to_s)
  FileUtils.mkdir_p(lib.to_s)
  lib
end)

define_method(:copy_data_libs, lambda do |prefix, unpack, wheel|
  source = Dir.glob(unpack.join('**', 'data', 'lib').to_s).find { |path| File.directory?(path) }
  fail_install("#{wheel} unpacked no data/lib") if source.nil?

  FileUtils.cp_r(File.join(source, '.'), reset_lib_dir(prefix).to_s)
  FileUtils.rm_rf(unpack.to_s)
end)

define_method(:install_data_libs, lambda do |prefix, wheel|
  pattern = data_lib_pattern(wheel)
  return if pattern.nil?

  copy_data_libs(prefix, unpack_data_libs(prefix, wheel, pattern), wheel)
end)

define_method(:tool_ready?, lambda do |prefix, target, tool, version|
  return false unless version_of(target) == version

  tool != 'clang-tidy' || Dir.glob(prefix.join('lib', 'clang', '**', '*.h').to_s).any?
end)

define_method(:fetch_wheel, lambda do |prefix, project, version, tag|
  url = wheel_url(project, version, tag)
  src_dir = prefix.join('src')
  FileUtils.mkdir_p(src_dir.to_s)
  wheel = src_dir.join(File.basename(URI(url).path))
  download(url, wheel.to_s) unless wheel.file? && wheel.size.positive?
  wheel
end)

define_method(:extract_tool, lambda do |wheel, tool, bin_dir|
  entry = entry_for(wheel, tool)
  temporary = bin_dir.join(".#{tool}.tmp")
  IO.popen(['unzip', '-p', wheel.to_s, entry], 'rb', err: File::NULL) do |io|
    File.binwrite(temporary.to_s, io.read)
  end
  fail_install("unzip failed on #{wheel} for #{entry}") unless $CHILD_STATUS.success?

  File.chmod(0o755, temporary.to_s)
  File.rename(temporary.to_s, bin_dir.join(tool).to_s)
end)

define_method(:install_tool, lambda do |prefix, project, tool, version, tag|
  bin_dir = prefix.join('bin')
  FileUtils.mkdir_p(bin_dir.to_s)
  target = bin_dir.join(tool)
  return if tool_ready?(prefix, target, tool, version)

  wheel = fetch_wheel(prefix, project, version, tag)
  extract_tool(wheel, tool, bin_dir)
  install_data_libs(prefix, wheel)
  puts "#{NAME}: installed #{tool} #{version}"
end)

define_method(:main, lambda do |argv|
  prefix, clang_format_version, clang_tidy_version = argv
  if prefix.nil? || prefix.empty? || clang_format_version.to_s.empty? || clang_tidy_version.to_s.empty?
    fail_install('usage: install_clang_wheels.rb PREFIX CLANG_FORMAT_VERSION CLANG_TIDY_VERSION')
  end

  tag = platform_tag
  prefix_path = Pathname.new(prefix)
  install_tool(prefix_path, 'clang-format', 'clang-format', clang_format_version, tag)
  install_tool(prefix_path, 'clang-tidy', 'clang-tidy', clang_tidy_version, tag)
end)

main(ARGV)
