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

def platform_tag
  host = RbConfig::CONFIG['host_os']
  arch = RbConfig::CONFIG['host_cpu']
  if host =~ /darwin/
    arch =~ /arm|aarch64/ ? 'macosx_11_0_arm64' : 'macosx_10_9_x86_64'
  elsif host =~ /linux/
    case arch
    when /x86_64|x64/
      'manylinux_2_17_x86_64'
    when /aarch64|arm64/
      'manylinux_2_17_aarch64'
    else
      fail_install("no published wheels for Linux #{arch}")
    end
  else
    fail_install("no published wheels for #{host}")
  end
end

def install_tool(prefix, project, tool, version, tag)
  bin_dir = prefix.join('bin')
  FileUtils.mkdir_p(bin_dir.to_s)
  target = bin_dir.join(tool)
  libs_ready = tool != 'clang-tidy' || Dir.glob(prefix.join('lib', 'clang', '**', '*.h').to_s).any?
  return if version_of(target) == version && libs_ready

  url = wheel_url(project, version, tag)
  src_dir = prefix.join('src')
  FileUtils.mkdir_p(src_dir.to_s)
  wheel = src_dir.join(File.basename(URI(url).path))
  download(url, wheel.to_s) unless wheel.file? && wheel.size.positive?

  entry = entry_for(wheel, tool)
  temporary = bin_dir.join(".#{tool}.tmp")
  IO.popen(['unzip', '-p', wheel.to_s, entry], 'rb', err: File::NULL) do |io|
    File.binwrite(temporary.to_s, io.read)
  end
  fail_install("unzip failed on #{wheel} for #{entry}") unless $CHILD_STATUS.success?

  File.chmod(0o755, temporary.to_s)
  File.rename(temporary.to_s, target.to_s)
  install_data_libs(prefix, wheel)
  puts "#{NAME}: installed #{tool} #{version}"
end

def version_of(path)
  return nil unless File.executable?(path)

  output = IO.popen([path.to_s, '--version'], err: %i[child out], &:read)
  output[/version\s+([0-9]+(?:\.[0-9]+)+)/i, 1]
rescue SystemCallError
  nil
end

def wheel_url(project, version, tag)
  payload = JSON.parse(fetch("https://pypi.org/pypi/#{project}/#{version}/json"))
  entry = payload['urls'].find do |candidate|
    name = candidate['filename']
    name.end_with?('.whl') && name.include?(tag)
  end
  fail_install("no #{project} #{version} wheel for #{tag}") if entry.nil?

  entry['url']
end

def download(uri_string, dest)
  uri = URI(uri_string)
  redirects = 5
  loop do
    raise "too many redirects for #{uri_string}" if redirects.zero?

    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
      http.request(Net::HTTP::Get.new(uri))
    end
    if response.is_a?(Net::HTTPRedirection)
      uri = URI(response['location'])
      redirects -= 1
      next
    end
    raise "GET #{uri_string} failed with #{response.code}" unless response.is_a?(Net::HTTPSuccess)

    File.binwrite(dest, response.body)
    return
  end
end

def fetch(uri_string, redirects = 5)
  raise "too many redirects for #{uri_string}" if redirects.zero?

  uri = URI(uri_string)
  response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
    http.request(Net::HTTP::Get.new(uri))
  end
  return fetch(response['location'], redirects - 1) if response.is_a?(Net::HTTPRedirection)
  raise "GET #{uri_string} failed with #{response.code}" unless response.is_a?(Net::HTTPSuccess)

  response.body
end

def entry_for(wheel, tool)
  listing = IO.popen(['unzip', '-Z1', wheel.to_s], err: File::NULL, &:read)
  fail_install("unzip failed on #{wheel}") unless $CHILD_STATUS.success?

  entry = listing.lines.map(&:strip).find { |path| path.end_with?("data/bin/#{tool}") }
  fail_install("#{wheel} has no #{tool} binary") if entry.nil?

  entry
end

def install_data_libs(prefix, wheel)
  listing = IO.popen(['unzip', '-Z1', wheel.to_s], err: File::NULL, &:read)
  return unless $CHILD_STATUS.success?

  data_lib = listing.lines.map(&:strip).find { |path| path.include?('/data/lib/') }
  return if data_lib.nil?

  pattern = "#{data_lib.split('/data/lib/').first}/data/lib/*"
  unpack = prefix.join('src', 'unpack')
  FileUtils.rm_rf(unpack.to_s)
  FileUtils.mkdir_p(unpack.to_s)
  ok = system('unzip', '-q', wheel.to_s, pattern, '-d', unpack.to_s)
  fail_install("unzip failed on #{wheel} for data/lib") unless ok

  source = Dir.glob(unpack.join('**', 'data', 'lib').to_s).find { |path| File.directory?(path) }
  fail_install("#{wheel} unpacked no data/lib") if source.nil?

  lib = prefix.join('lib')
  FileUtils.rm_rf(lib.to_s)
  FileUtils.mkdir_p(lib.to_s)
  FileUtils.cp_r(File.join(source, '.'), lib.to_s)
  FileUtils.rm_rf(unpack.to_s)
end

def fail_install(message)
  warn "#{NAME}: #{message}"
  exit 2
end

prefix = ARGV[0]
clang_format_version = ARGV[1]
clang_tidy_version = ARGV[2]
if prefix.nil? || prefix.empty? || clang_format_version.to_s.empty? || clang_tidy_version.to_s.empty?
  fail_install('usage: install_clang_wheels.rb PREFIX CLANG_FORMAT_VERSION CLANG_TIDY_VERSION')
end

tag = platform_tag
prefix_path = Pathname.new(prefix)
install_tool(prefix_path, 'clang-format', 'clang-format', clang_format_version, tag)
install_tool(prefix_path, 'clang-tidy', 'clang-tidy', clang_tidy_version, tag)
