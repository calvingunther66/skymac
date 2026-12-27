import SwiftUI

/// A quiet page: a title, then sections apart by space and hairlines.
public struct PageScroll<Content: View, Trailing: View>: View {
    private let title: String
    private let trailing: Trailing
    private let content: Content

    public init(title: String, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        (self.title, self.trailing, self.content) = (title, trailing(), content())
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 12)
                    trailing
                }
                content
            }
            .padding(28)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

extension PageScroll where Trailing == EmptyView {
    public init(_ title: String, @ViewBuilder content: () -> Content) { self.init(title: title, trailing: { EmptyView() }, content: { content() }) }
}

public struct PageSection<Content: View>: View {
    private let title: String
    private let content: Content

    public init(title: String, @ViewBuilder content: () -> Content) { (self.title, self.content) = (title, content()) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Divider()
            content
        }
    }
}
