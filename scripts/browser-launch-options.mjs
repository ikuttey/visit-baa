// Optional executable and explicit HTTP proxy for isolated QA runners.
// Never enable a TLS override here: verify the proxy certificate in the runner.
export function browserLaunchOptions(defaultChannel) {
  return {
    headless:true,
    ...(process.env.CHROMIUM_EXECUTABLE_PATH?{executablePath:process.env.CHROMIUM_EXECUTABLE_PATH}:defaultChannel?{channel:defaultChannel}:{}),
    ...(process.env.VISIT_BAA_BROWSER_PROXY?{proxy:{server:process.env.VISIT_BAA_BROWSER_PROXY,bypass:'localhost,127.0.0.1'}}:{})
  };
}
