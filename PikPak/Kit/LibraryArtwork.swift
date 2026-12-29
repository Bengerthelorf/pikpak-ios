#if !arch(wasm32)
import Foundation

extension MetadataServices {
    /// A restored library is a set of metadata, never a grant to contact a site.
    /// Apply the current device's permissions on a copy used by the UI. The
    /// original records are retained if a disabled source is re-enabled.
    func display(_ library: CatalogPreferences) -> CatalogPreferences {
        var view = library
        for (key, entry) in library.metadata {
            var safe = entry
            safe.posters = entry.posters.compactMap { permittedImage($0, from: entry, field: "cover") }
            safe.stills = entry.stills.compactMap { permittedImage($0, from: entry, field: "still") }
            for i in safe.cast.indices {
                if let url = safe.cast[i].portrait {
                    safe.cast[i].portrait = permittedImage(url, from: entry, field: "portrait")
                }
            }
            if var facts = safe.facts {
                for index in facts.crew.indices {
                    if let url = facts.crew[index].portrait {
                        facts.crew[index].portrait = permittedImage(url, from: entry, field: "portrait")
                    }
                }
                safe.facts = facts
            }
            view.metadata[key] = safe
        }
        for (key, value) in library.corrections {
            if let id = value.match, let match = library.metadata[id] {
                view.corrections[key]?.poster = value.poster.flatMap { permittedImage($0, from: match, field: "cover") }
                view.corrections[key]?.backdrop = match.provider != .tmdb ? nil :
                    value.backdrop.flatMap { permittedImage($0, from: match, field: "still") }
            } else {
                view.corrections[key]?.poster = nil
                view.corrections[key]?.backdrop = nil
            }
        }
        return view
    }

    private func permittedImage(_ url: URL, from entry: Metadata, field: String) -> URL? {
        guard let host = url.host?.lowercased(), url.absoluteString.asHTTPS != nil, url.fragment == nil else { return nil }
        let provider = String(entry.key.prefix { $0 != "/" })
        switch entry.provider {
        case .personal: return nil
        case .tmdb:
            guard host == "image.tmdb.org", url.port == nil, url.path.hasPrefix("/t/p/") else { return nil }
            return url
        case .pornDB:
            guard keys.adultEnabled, ["cdn.theporndb.net","thumb.theporndb.net"].contains(host),
                  url.port == nil else { return nil }
            return url
        case .rules:
            guard let rule = rules.first(where: { $0.id == provider }), keys.enabledRules.contains(rule.consentKey),
                  !rule.restricted || keys.adultEnabled else { return nil }
            return rule.art(url.absoluteString, field: field)
        case .embedded:
            guard keys.adultEnabled, let source = LocalSource.movies.first(where: { $0.id == provider }),
                  keys.enabledRules.contains(source.consentKey) else { return nil }
            return source.image(url)
        case .metaTube:
            guard keys.adultEnabled, let base = Self.resource(keys.metaTube) else { return nil }
            if base.host?.lowercased() == host && url.port == base.port && url.path.hasPrefix(base.path) { return url }
            return LocalSource.movies.first { $0.id.lowercased() == provider.lowercased() }?.image(url)
        }
    }
}
#endif
