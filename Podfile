platform :ios, '17.0'

target 'TUM' do
  use_frameworks!
  # 5.5+ : OneSignal_disable_swizzling (évite conflit avec nos push APNs directs)
  pod 'OneSignalXCFramework', '~> 5.5'
  pod 'Google-Mobile-Ads-SDK'
  pod 'FirebaseAnalytics'
end

target 'OneSignalNotificationServiceExtension' do
  use_frameworks!
  pod 'OneSignalXCFramework', '~> 5.5'
end