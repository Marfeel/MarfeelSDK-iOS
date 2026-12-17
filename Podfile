# Uncomment the next line to define a global platform for your project
platform :ios, '11.0'
workspace 'CompassSDK'
  
  target 'CompassSDK' do
    project 'CompassSDK.xcodeproj'
    # Comment the next line if you don't want to use dynamic frameworks
    use_frameworks!

    # Pods for CompassSDK

    target 'CompassSDKTests' do
      # Pods for testing
    end
  end

  target 'Playground' do
    platform :ios, '13.0'
    project 'Playground/Playground.xcodeproj'
    # Comment the next line if you don't want to use dynamic frameworks
    use_frameworks!

    #pod 'MarfeelSDK-iOS', '~> 2.9.1'
    pod 'SwiftUIIntrospect', '~> 1.0'
    pod 'MarfeelSDK-iOS', :path => '.'
  end

# The current Xcode does not build for a deployment target below 15.0.
post_install do |installer|
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      if config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'].to_f < 15.0
        config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0'
      end
    end
  end
end
