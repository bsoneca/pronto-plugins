Pod::Spec.new do |s|
  s.name = 'ProntoTerminal'
  s.version = '0.1.0'
  s.summary = 'Native DivKit terminal view for Expo'
  s.author = 'Pronto'
  s.license = { :type => 'Proprietary' }
  s.homepage = 'https://github.com/bsoneca/pronto-plugins'
  s.source = { :git => 'https://github.com/bsoneca/pronto-plugins.git' }
  s.platform = :ios, '15.1'
  s.swift_version = '5.9'
  s.static_framework = true
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.source_files = '**/*.swift'

  s.dependency 'ExpoModulesCore'
  s.dependency 'DivKit', '33.9.0'
end
