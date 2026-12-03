import SourceryRuntime

enum AutoRegisterable {
    static func generate(types: Types, annotations: Annotations) -> String {
        var lines: [String] = []
        lines.append(contentsOf: annotations.imports.map { "import \($0)" })
        lines.append("")

        let sortedProtocols = types.protocols
            .filter(\.isAutoRegisterable)
            .sorted(by: { $0.name < $1.name })

        let customContainerName = annotations.containerName
        if let customContainerName {
            lines.append("public final class \(customContainerName): SharedContainer {")
            lines.append("@TaskLocal public static var shared = \(customContainerName)()".indent())
            lines.append("public let manager = ContainerManager()".indent())

            let sortedPreviews: [(Type, Type)] = (types.classes + types.structs)
                .filter { $0.name.hasPrefix("Preview") }
                .compactMap { classType in
                    guard let protocolType = sortedProtocols.first(where: { type in
                        // `type.implements.keys` contains the module name as well, use only the last part
                        let implementing = classType.implements.keys.map {
                            $0.split(separator: ".").last.map(String.init) ?? $0
                        }
                        return implementing.contains(where: { $0 == type.name })
                    }) else {
                        return nil
                    }
                    return (classType, protocolType)
                }
                .sorted(by: { $0.0.name < $1.0.name })

            if !sortedPreviews.isEmpty {
                lines.append(.emptyLine)
                lines.append("init() {".indent())
                sortedPreviews.forEach { (classType, protocolType) in
                    let registrationName = protocolType.name.withLowercaseFirst().withoutLastCamelCasedPart()
                    lines.append("\(registrationName).context(.preview) { \(classType.name)() }".indent(level: 2))
                }
                lines.append("}".indent())
            }

            lines.append("}")
            lines.append(.emptyLine)
        }
        let containerName = customContainerName ?? "Container"

        lines.append("extension \(containerName) {")

        sortedProtocols.forEach { type in
            if let registrationValues = type.registrationValues {
                // If the registration values are specified we can use the regular `Factory`
                let nameAndValuePairs = registrationValues.components(separatedBy: ",")
                nameAndValuePairs.forEach { pair in
                    let nameAndValue = pair.components(separatedBy: "=")
                    guard nameAndValue.count == 2 else { return }
                    let registrationName = nameAndValue[0]
                    addFactoryRegistration(to: &lines, registrationName: registrationName, typeName: type.name, scope: type.factoryScope)
                }
            } else if let autoRegisterTypes = type.autoRegisterTypes {
                autoRegisterTypes.forEach {
                    addFactoryRegistration(to: &lines, registrationName: $0.name.withLowercaseFirst(), typeName: type.name, scope: type.factoryScope)
                }
            } else {
                let registrationName = type.name.withLowercaseFirst().withoutLastCamelCasedPart()
                let initParameters = type.registrationParameters(in: types)

                if !initParameters.isEmpty {
                    let parameterType: String
                    // Factory works with tuples for more than 1 parameter.
                    if initParameters.count == 1 {
                        // If we have a single parameter we directly set it.
                        parameterType = initParameters[0].typeName.name
                    } else {
                        // If there are more parameters we create a tuple with the types, e.g. `(String, Int)`.
                        // The tuple is unlabeled so `make(_:_:)` can take the parameters as a parameter pack.
                        parameterType = "(\(initParameters.map { $0.typeName.name }.joined(separator: ", ")))"
                    }
                    // If there is an init we use `ParameterFactory` so we can specify the parameters we have to supply to the init.
                    addParameterFactoryRegistration(
                        to: &lines,
                        registrationName: registrationName,
                        parameterType: parameterType,
                        typeName: type.name,
                        scope: type.factoryScope
                    )
                } else {
                    // If there is no init method in the protocol we can use the regular `Factory`
                    addFactoryRegistration(to: &lines, registrationName: registrationName, typeName: type.name, scope: type.factoryScope)
                }
            }
        }
        lines.append("}")
        lines.append(.emptyLine)

        let sortedSkeletons: [(Type, Type)] = (types.classes + types.structs)
            .filter { $0.name.hasPrefix("Skeleton") }
            .compactMap { classType in
                guard let protocolType = sortedProtocols.first(where: { type in
                    // `type.implements.keys` contains the module name as well, use only the last part
                    let implementing = classType.implements.keys.map {
                        $0.split(separator: ".").last.map(String.init) ?? $0
                    }
                    return implementing.contains(where: { $0 == type.name })
                }) else {
                    return nil
                }
                return (classType, protocolType)
            }
            .sorted(by: { $0.0.name < $1.0.name })

        if !sortedSkeletons.isEmpty {
            lines.append("extension \(containerName) {")
            lines.append("public static let skeleton: \(containerName) = {".indent())
            lines.append("let container = \(containerName)()".indent(level: 2))
            sortedSkeletons.forEach { (classType, protocolType) in
                let registrationName = protocolType.name.withLowercaseFirst().withoutLastCamelCasedPart()
                lines.append("container.\(registrationName).register { \(classType.name)() }".indent(level: 2))
            }
            lines.append("return container".indent(level: 2))
            lines.append("}()".indent())
            lines.append("}")
            lines.append(.emptyLine)
        }

        if let customContainerName, let propertyWrapperName = annotations.propertyWrapperName {
            lines.append("@propertyWrapper public struct \(propertyWrapperName)<T> {")
            lines.append("public static func make(_ keyPath: KeyPath<\(customContainerName), Factory<T>>) -> T {".indent())
            lines.append("\(customContainerName).shared[keyPath: keyPath].resolve()".indent(level: 2))
            lines.append("}".indent())
            lines.append(.emptyLine)
            lines.append("/// Makes a dependency that needs parameters for its init, for implementations whose init has parameters.".indent())
            lines.append("public static func make<each P>(_ keyPath: KeyPath<\(customContainerName), ParameterFactory<(repeat each P), T>>, _ parameters: repeat each P) -> T {".indent())
            lines.append("\(customContainerName).shared[keyPath: keyPath]((repeat each parameters))".indent(level: 2))
            lines.append("}".indent())
            lines.append(.emptyLine)
            lines.append("private var injected: Injected<T>".indent())
            lines.append(.emptyLine)
            lines.append("public init(_ keyPath: KeyPath<\(customContainerName), Factory<T>>) {".indent())
            lines.append("self.injected = .init(keyPath)".indent(level: 2))
            lines.append("}".indent())
            lines.append(.emptyLine)
            lines.append("/// Manages the wrapped dependency.".indent())
            lines.append("public var wrappedValue: T {".indent())
            lines.append("get { return injected.wrappedValue }".indent(level: 2))
            lines.append("mutating set { injected.wrappedValue = newValue }".indent(level: 2))
            lines.append("}".indent())
            lines.append(.emptyLine)
            lines.append("/// Unwraps the property wrapper granting access to the resolve/reset function.".indent())
            lines.append("public var projectedValue: Injected<T> {".indent())
            lines.append("get { return injected.projectedValue }".indent(level: 2))
            lines.append("mutating set { injected.projectedValue = newValue }".indent(level: 2))
            lines.append("}".indent())
            lines.append(.emptyLine)
            lines.append("/// Grants access to the internal Factory.".indent())
            lines.append("public var factory: Factory<T> {".indent())
            lines.append("injected.factory".indent(level: 2))
            lines.append("}".indent())
            lines.append(.emptyLine)
            lines.append("/// Allows the user to force a Factory resolution at their discretion.".indent())
            lines.append("public mutating func resolve(reset options: FactoryResetOptions = .none) {".indent())
            lines.append("injected.resolve(reset: options)".indent(level: 2))
            lines.append("}".indent())
            lines.append("}")
            lines.append(.emptyLine)
            lines.append("extension \(propertyWrapperName): @unchecked Sendable where T: Sendable { }")
            lines.append(.emptyLine)
        }

        return lines.joined(separator: .newLine) + .newLine
    }

    private static func addFactoryRegistration(
        to lines: inout [String],
        registrationName: String,
        typeName: String,
        scope: String?
    ) {
        lines.append("public var \(registrationName): Factory<\(typeName)> {".indent(level: 1))
        lines.append("self { fatalError(\"\(typeName) not registered\") }\(scope.flatMap { ".\($0)" } ?? "")".indent(level: 2))
        lines.append("}".indent(level: 1))
    }

    private static func addParameterFactoryRegistration(
        to lines: inout [String],
        registrationName: String,
        parameterType: String,
        typeName: String,
        scope: String?
    ) {
        lines.append("public var \(registrationName): ParameterFactory<\(parameterType), \(typeName)> {".indent(level: 1))
        lines.append("self { _ in fatalError(\"\(typeName) not registered\") }\(scope.flatMap { ".\($0)" } ?? "")".indent(level: 2))
        lines.append("}".indent(level: 1))
    }
}
