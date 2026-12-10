import SwiftUI
import MarfeelSDK_iOS

struct NewsletterView: View {
    private let newsletters = Newsletters.shared

    @State private var listed: [Newsletter] = []
    @State private var email = ""
    @State private var result = "—"

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("List the newsletters of the site, read the sample of the first one and subscribe an email to it. The state shows only when the CDP knows the reader.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)

                    TextField("Email", text: $email)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .autocapitalization(.none)
                        .keyboardType(.emailAddress)

                    HStack(spacing: 24) {
                        Button("List", action: list)
                        Button("Sample", action: sample)
                        Button("Subscribe", action: subscribe)
                    }
                    .padding(.vertical, 4)

                    Text(result)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color(.systemGray6))
                        .cornerRadius(6)
                }
                .padding()
            }
            .navigationTitle("Newsletters")
        }
    }

    private func list() {
        result = "Loading…"
        newsletters.getNewsletters { outcome in
            show(outcome) { list in
                listed = list
                return list.isEmpty
                    ? "No newsletters listed"
                    : list.map { "\($0.name) (\($0.id)): \($0.state ?? "no state")\($0.subscribersOnly ? " [subscribers only]" : "")" }.joined(separator: "\n")
            }
        }
    }

    private func sample() {
        guard let first = listed.first else { return }
        result = "Loading…"
        newsletters.getSampleEdition(id: first.id) { outcome in
            show(outcome) { html in "Sample of \(first.name): \(html.count) characters\n\(html.prefix(300))" }
        }
    }

    private func subscribe() {
        guard let first = listed.first else { return }
        result = "Subscribing…"
        newsletters.subscribe(
            newsletterIds: [first.id],
            email: email.trimmingCharacters(in: .whitespaces)
        ) { outcome in
            show(outcome) { results in results.map { "\($0.id): \($0.status)" }.joined(separator: "\n") }
        }
    }

    /// The completions run off the main thread.
    private func show<T>(_ outcome: Result<T, NewsletterError>, _ describe: @escaping (T) -> String) {
        DispatchQueue.main.async {
            switch outcome {
            case .success(let value):
                result = describe(value)
            case .failure(let error):
                result = "Error (status \(error.status.map(String.init) ?? "none")): \(error.message)"
            }
        }
    }
}
