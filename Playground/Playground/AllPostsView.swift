//
//  AllPostsView.swift
//  Playground
//
//  Created by Marc García Lopez on 02/05/2023.
//

import SwiftUI
import Combine
import SwiftUIIntrospect
import MarfeelSDK_iOS

private let blogListModuleName = "blog-list"

struct AllPosts: View {
    @EnvironmentObject var store: BlogPostsStore
    @State private var scrollView: UIScrollView?

    private var recirculationLinks: [(BlogPost, RecirculationLink)] {
        store.blogPosts.enumerated().map { index, post in
            (post, RecirculationLink(url: post.url, position: index))
        }
    }

    var body: some View {
        NavigationView {
            ScrollView {
                SdkFeaturesPanel()
                ForEach(Array(recirculationLinks.enumerated()), id: \.element.0.id) { _, pair in
                    let (post, link) = pair
                    NavigationLink(destination: BlogPostView(blogPost: post)) {
                        BlogPostCardList(blogPost: post)
                            .onAppear {
                                Recirculation.shared.trackImpression(
                                    name: blogListModuleName,
                                    link: link
                                )
                            }
                    }
                    .simultaneousGesture(TapGesture().onEnded {
                        Recirculation.shared.trackClick(
                            name: blogListModuleName,
                            link: link
                        )
                    })
                }
            }
            .navigationTitle("All blog posts")
            .listStyle(InsetListStyle())
            .introspect(.scrollView, on: .iOS(.v13, .v14, .v15, .v16, .v17, .v18)) {
                scrollView = $0
             }
            .onAppear(perform: {
                CompassTracker.shared.setLandingPage("landing page")
                CompassTracker.shared.setUserType(.logged)
                CompassTracker.shared.addUserSegment("segment1")
                CompassTracker.shared.addUserSegment("segment1")
                CompassTracker.shared.addUserSegment("segment2")
                CompassTracker.shared.setSessionVar(name: "lolo", value: "lola")
                CompassTracker.shared.setSessionVar(name: "lolo2", value: "lola2")
                CompassTracker.shared.setUserVar(name: "hihi", value: "haha")
                CompassTracker.shared.setUserVar(name: "hihi2", value: "haha2")
                CompassTracker.shared.trackScreen(name: "ios homepage", scrollView: scrollView)
                CompassTracker.shared.setPageMetric(name: "metric_string", value: 100)

                Recirculation.shared.trackEligible(
                    name: blogListModuleName,
                    links: recirculationLinks.map { $0.1 }
                )
            })
        }
    }
}

// MARK: - SDK features

private let sdkFeaturesUrl = URL(string: "https://api.newsroom.bi/api/site/sdk/features?siteId=1659")!

/// Shows the answer of the features endpoint for the site of the Playground, and the CDP
/// state as an app can read it. The SDK makes its own request: this one is only for the screen.
struct SdkFeaturesPanel: View {
    @State private var requested = false
    @State private var answer = "loading…"
    @State private var masterId: String?

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SDK features").font(.headline)
            Text("GET \(sdkFeaturesUrl.absoluteString)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary)
            Text(answer)
                .font(.system(size: 12, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(.systemGray6))
                .cornerRadius(6)
            Text("CDP master_id: \(masterId ?? "nil (CDP off, or not resolved yet)")")
                .font(.system(size: 12, design: .monospaced))
        }
        .padding()
        .onAppear(perform: load)
        .onReceive(timer) { _ in masterId = Cdp.shared.getMasterId() }
    }

    /// One request per app launch: the view appears again when the reader comes back to the list.
    private func load() {
        masterId = Cdp.shared.getMasterId()
        guard !requested else { return }
        requested = true

        var request = URLRequest(url: sdkFeaturesUrl)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10

        URLSession.shared.dataTask(with: request) { data, response, error in
            let text: String
            if let error = error {
                text = "Request failed: \(error.localizedDescription)"
            } else if let http = response as? HTTPURLResponse {
                let body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                text = "HTTP \(http.statusCode)\n\(body.isEmpty ? "(empty body)" : body)"
            } else {
                text = "Request failed: no HTTP response"
            }
            DispatchQueue.main.async { answer = text }
        }.resume()
    }
}
