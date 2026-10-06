#!/usr/bin/env ruby
require 'yaml'
require 'tmpdir'
require 'open3'
require 'fileutils'
root=File.expand_path('..', __dir__)
workflow=File.join(root,File.directory?(File.join(root,'base-image')) ? '.github/workflows/publish-base.yml' : '.github/workflows/publish.yml')
dockerfile=File.join(root,File.directory?(File.join(root,'base-image')) ? 'base-image/Dockerfile' : 'Dockerfile')
checks={
  'provenance'=>->(w,d){w['jobs']['publish']['steps'].find{|s|s['uses'].to_s.start_with?('docker/build-push-action')}['with']['provenance']='mode=max'},
  'SBOM'=>->(w,d){w['jobs']['publish']['steps'].find{|s|s['uses'].to_s.start_with?('docker/build-push-action')}['with']['sbom']=false},
  'Git info'=>->(w,d){w['jobs']['publish']['steps'].find{|s|s['uses'].to_s.start_with?('docker/build-push-action')}['env']['BUILDX_GIT_INFO']='true'},
  'source input'=>->(w,d){w['jobs']['publish']['steps'].find{|s|s['uses'].to_s.start_with?('docker/build-push-action')}['with']['build-args']+="\nSOURCE_URL=private-source"},
  'attestation'=>->(w,d){w['jobs']['publish']['steps']<<{'uses'=>'actions/attest@v4'}},
  'author label'=>->(w,d){d<<"\nLABEL org.opencontainers.image.authors=fixture\n"},
  'old package'=>->(w,d){w['jobs']['publish']['steps'].each{|s|s['run']=s['run'].gsub('/icool-wordpress-base-public','/icool-wordpress-base') if s['run']}}
}
Dir.mktmpdir('icool-privacy-test') do |dir|
  path=File.join(dir,'workflow.yml');df=File.join(dir,'Dockerfile')
  runner=File.join(root,'scripts/validate-publication-privacy.rb')
  FileUtils.cp(workflow,path);FileUtils.cp(dockerfile,df)
  _,err,status=Open3.capture3('ruby',runner,path,df)
  abort "Positive privacy check failed: #{err}" unless status.success?
  checks.each do |name,mutate|
    w=YAML.safe_load(File.read(workflow),aliases:false);d=File.read(dockerfile);mutate.call(w,d)
    File.write(path,YAML.dump(w));File.write(df,d)
    _,_,status=Open3.capture3('ruby',runner,path,df)
    abort "Privacy regression not rejected: #{name}" if status.success?
  end
end
puts "Privacy regression checks passed (positive + #{checks.size} rejection cases)"
