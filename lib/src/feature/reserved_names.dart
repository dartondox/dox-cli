/// Names that the generated code can not use, because the code would not
/// compile. Made from the exports of dox_core, dox_orm, dox_auth,
/// dox_migration and test (Dox 3.3) with the analyzer.
class ReservedNames {
  const ReservedNames._();

  /// true when a class can not have the name [name]
  static bool isType(String name) => _types.contains(name);

  /// true when a member of a model can not have the name [name]
  static bool isMember(String name) {
    return _members.contains(name) || isWord(name);
  }

  /// true for a word of Dart, or a type with a small first letter
  static bool isWord(String name) => _words.contains(name);

  static final Set<String> _types = _split('''
AESEncryptor Ability Accepted AccessToken AccessTokenAuthDriver
AccessTokenTables AdaptedServer After AfterCommitCallback
AfterCommitCallbacks AfterOrEqual AfterOrEqualRule AfterResponse AllowEmpty
Alpha AlphaDash AlphaNumeric AlphaRule AnySchema ApiDeprecated ApiIgnore
AppConfig AppRoutes ArgumentError AssertionError AsyncCheckFunction
AsyncRule AsyncSuperCheckFunction Audience Auth AuthConfig AuthDriver
AuthEngine AuthFlags AuthGuard AuthMiddleware AuthProvider
BadRequestException BaseSchema Before BeforeOrEqual BeforeOrEqualRule
BelongsTo BetweenRule BigInt Body BodyKind BoolCast BoolSchema BuiltInRule
BuiltInServer CORSConfig Cache CacheConfig CacheEncrypter CacheFlags
CacheLock CacheManager CacheStore Can CancelModelEvent Cast CheckFunction
ClientLanguage CoerceBuilder Column ColumnDefinition ColumnType CommandType
Comparable Comparator Computed ConcurrentModificationError Confirmed
ConnectionConfig ConsoleQueryPrinter ControllerAction CoreFlags Crypt
CryptCacheEncrypter CsrfMiddleware CursorPagination CustomMatcher
CustomServer DBDriver DataPath DatabaseConfig DatabaseTransaction
DateFormatted DateSchema DateTime DateTimeCopyWith DateTimeStringRule
Declined DecryptException DefaultMessages DefaultSchema Deprecated Describe
Description Different Digits DigitsBetween Dimensions DimensionsRule DocsUi
DownloadableFile Dox DoxController DoxCookie DoxEnv DoxModel DoxProvider
DoxRequest DoxResponse DoxTestClient Driver Dto DtoChecks DtoErrors
DtoRegistry DtoSchema DtoState Duration ECDSAAlgorithm ECPrivateKey
ECPublicKey ETag EdDSAAlgorithm EdDSAPrivateKey EdDSAPublicKey Email
EmailRule EndsWith EndsWithRule Enum EnumByName EnumCast EnumName EnumSchema
Env EnvException EnvKey EnvReader Error ErrorFormatter ErrorListener
ErrorPageRenderer Exception ExceptionHandler ExcludeIf ExcludeSchema
ExcludeUnless ExcludeWhen Exists ExistsRule Expando FILE_DOWNLOAD_HEADER
FallbackCondition FieldCompare FileExtensionRule FileInput FileQueryPrinter
FileSchema FileTypes Filled Finalizer FluentSchema ForbiddenHttpException
ForeignIdColumnDefinition ForeignKeyDefinition FormatException Func0 Func1
Func2 Func3 Func4 Func5 Func6 Function Future FutureExtensions
FutureIterable FutureRecord2 FutureRecord3 FutureRecord4 FutureRecord5
FutureRecord6 FutureRecord7 FutureRecord8 FutureRecord9 Gate GateAfter
GateBefore GateCheck GateFallback GateRequest GateResponse GlobalMiddleware
GreaterThan GreaterThanField GreaterThanOrEqualField GreaterThanRule
GrpcStream GuestMiddleware HMACAlgorithm HasMany HasManyThrough HasOne
HasOneThrough Hash HealthCheck HealthCheckFunction HexColor
HttpStatusException IAuth IAuthHelpers IAuthMiddleware IDoxMiddleware
IDoxNextMiddleware IDoxRequest IDoxTerminableMiddleware IHttpException Image
ImageSize In IncludesRule IndexError Info Inject IntSchema
IntegerDivisionByZeroException InternalErrorException Invalid Invocation
IocContainer IocFactory Ip IpRule IsolateBus IssueCodes IssueMaps Iterable
IterableExtensions Iterator JSON JWT JWTAlgorithm JWTException
JWTExpiredException JWTInvalidException JWTKey JWTNotActiveException
JWTParseException JWTUndefinedException JoinClause JoinWithAnd Json
JsonBlockWriter JsonBodyReader JsonCast JsonKeys JsonObjectReader
JsonObjectWriter JsonReadable JsonRun JsonSchemaTools JsonWritable
JsonWriter JwtAuthDriver KeyCase KeyDerivation Length LengthRule LessThan
LessThanField LessThanOrEqualField LessThanRule List ListCast ListSchema
ListText LiteralSchema LockTimeoutException LogContext LogEvent LogListener
LogMiddleware Logger LoggerConfig LoginThrottle LoginThrottledException
Lowercase ManyToMany ManyToManyWrites Map MapEntry MapExtensions MapSchema
MassAssignmentException Match Matcher Max MaxItems MaxItemsRule MaxLength
MaxLengthRule MaxRule MaxSize MaxSizeRule Maybe MessageRequest
MessageResolver MethodNotAllowedHttpException MethodOverride Migration
MigrationEntry MigrationException MigrationStatus Migrator MimeTypes
MimeTypesRule Mimes MimesRule Min MinItems MinItemsRule MinLength
MinLengthRule MinRule MinSize MinSizeRule Model ModelEvent
ModelEventListener ModelListVisibility ModelNotFoundException ModelObserver
MorphMany MorphOne MorphTo MultipleOfRule MultipleRecordsFoundException
MysqlException MysqlGrammar MysqlNativeDriver MysqlQueryCancelledException
Name NativeDrivers Never Next NextMiddlewareFunction NoSuchMethodError
NotFoundHttpException NotIn Null NullableIterableExtensions NullableSchema
NumSchema NumberChecks Object ObjectSchema OnPlatform OpenApi OpenApiConfig
OpenApiDocument OpenApiOperation OpenApiRegistry OpenApiRouteBinding
OpenApiSecurity OptionalSchema OrDefault OrmFlags OrmStrict OutOfMemoryError
Pagination ParallelWaitError ParseResult ParseState Password Pattern
Patterns PayloadTooLargeException PgException PgQueryCancelledException
PgServerException PivotSyncResult Policy PortConfig Positive PostgresGrammar
PostgresNativeDriver PresenceUnknown PresenceVerifier Present
PrettyQueryPrinter Processors Prohibited ProhibitedIf Query QueryBuilder
QueryCancelToken QueryEvent QueryException QueryListener QueryPrinter
RSAAlgorithm RSAPrivateKey RSAPublicKey Range RangeError RateLimit
RateLimitKey RawRequestHandler Record RedisOptions RedisQueueFullError
RedisTimeoutError RefineRule RegExp RegExpMatch Regex RegexRule
RelationWrites ReplicaDriver Request RequestAround RequestBody RequestFile
RequestHandling RequestId RequestTimeout RequestValidator RequiredIf
RequiredUnless RequiredWhen RequiredWhenIssue RequiredWith RequiredWithout
RequiredWithoutAll Response ResponseDoc ResponseHandlerInterface Retry Route
RouteBinder RouteBinding RouteErrorRenderer Router RowFinder Rule
RuleContext RuneIterator Runes Same ScalarOptions ScalarTheme Schema
SchemaConstants SchemaGrammar Scope SecretKey Security SecurityHeaders
SecurityScheme Seeder SeederRunner Serialize SerializeWriter Serializer
Server ServerAdapter ServerBinder ServerFile ServerSettings ServerTiming
ServerTls Session SessionAuthDriver SessionConfig SessionMiddleware Set
SimplePagination Sink Skip SoftDeletes Source SqlQueryBuilder SqliteGrammar
StackOverflowError StackTrace StandardIssue StandardResult StandardSchema
StartsWith StartsWithRule StateError StatementCache Stopwatch Stream
StreamFile StreamMatcher StrictConfig String StringBuffer StringDescription
StringSchema StringSink Summary SuperCheckFunction SuperRefineRule Symbol
Table TableCommand Tags TestFailure TestLocation TestOn TestResponse
TextCase TextCodec Throws Timeout TlsOptions TokenMismatchException
TooManyRequestsException TransformSchema TrashedObserver Trim Type TypeError
TypeMatcher UNKNOWN Ulid UnAuthorizedException Undefined UnimplementedError
UnionSchema Unique UniqueItems UniqueRule UnknownKeys UnsupportedError
UnsupportedMediaTypeException Uppercase Uri UriData Url UrlRule
UserCacheDriver Uuid UuidRule ValidateSignature ValidationException
ValidationFlags ValidationIssue Validator WEB_SOCKET_DEFAULT_ROOM_NAME
WEB_SOCKET_EVENT_KEY WEB_SOCKET_JOIN_ROOM_EVENT_NAME WEB_SOCKET_MESSAGE_KEY
WEB_SOCKET_ROOM_KEY WEB_SOCKET_SENDER_KEY WeakReference WebSocketHandler
''');

  static final Set<String> _members = _split('''
addSubstitutionValues afterCommit aggregate aggregateKeys aggregateSelects
all applyGlobalScopes avg beginTransaction cancelToken cancelWith chunk
chunkById columnsToMap connection convertToMap count countOf create
createdAt crossJoin cursor cursorPaginate customPreloadList dbDriver debug
decrement delete distinct doesntExist exists existsKeys fillable find
findOrFail first firstOrCreate firstOrFail firstOrNew forPage forceCreate
forceDelete forceFill forceUpdate foreignKeyName forgetObservers fresh
fromMap fromSub get getChanges getDirty getFirst getFromQuery
getGroupByQuery getJoinQuery getLimitQuery getLockQuery getOrderByQuery
getOriginal getPreload getRawQuery getSelectQuery getUnionQuery
getWhereQuery globalScopes groupBy groupByRaw groupWheres guarded has
hasAggregates hasFromSub hasGlobalScopes hasKnownPrimaryKey hasLock
hasModelHooks hasNoRows hasRows hasUnion hasWhere hash hashAll
hashAllUnordered hashCode having havingRaw helper hidden inRandomOrder
increment initPreload insert insertGetId insertMany insertMultiple
insertOrIgnore isClean isDirty isDistinct isSoftDeletes isUnguarded join
joinRaw joinSub latest lazy lazyById leftJoin leftJoinRaw leftJoinSub limit
limitKey listenEvents lockForUpdate logger makeHidden makeVisible max min
morphMap morphModel morphTypeOf noSuchMethod observe offset offsetKey oldest
onCreated onCreating onDeleted onDeleting onForceDeleted onForceDeleting
onRestored onRestoring onSaved onSaving onTrashed onUpdated onUpdating
onWriteConnection onlyTrashed orHaving orHavingRaw orWhere orWhereAll
orWhereAny orWhereBetween orWhereColumn orWhereDate orWhereDay
orWhereDoesntHave orWhereExists orWhereGroup orWhereHas orWhereIn
orWhereJsonContains orWhereJsonDoesntContain orWhereLike orWhereMonth
orWhereNot orWhereNotBetween orWhereNotExists orWhereNotIn orWhereNotLike
orWhereNotNull orWhereNull orWhereRaw orWhereTime orWhereYear orderBy
orderByDesc orderByRaw originalMap paginate pluck pluckMap preload
preloadList primaryKey query queryBuilder rawQuery readsRowDates refresh
related relationsQueryMatcher relationsResultMatcher reload
removeEventListener reorder replicate resetSubstitutionValues restore
rightJoin rightJoinRaw runtimeType save saveQuietly select selectQueryString
selectRaw self setAggregate setColumnValue setComputedValues setPrimaryKey
sharedLock shouldDebug simplePaginate skip sole substitutionValues sum table
tableAlias tableColumns tableName take tempIdValue timestampsColumn toJson
toMap toRawSql toSql toString touch touchQuietly transaction trashedOnly
truncate unguarded union unionAll unless update updateOrCreate
updateOrInsert updatedAt upsert useConnectionOf usesWriteConnection valueOf
visibleFields visibleOnly wasChanged wasRecentlyCreated when whenValue where
whereAll whereAny whereBetween whereColumn whereCount whereDate whereDay
whereDoesntHave whereExists whereGroup whereHas whereIn whereJsonContains
whereJsonDoesntContain whereLike whereMonth whereNot whereNotBetween
whereNotExists whereNotIn whereNotLike whereNotNull whereNull whereRaw
whereTime whereYear withAvg withConnection withCount withExists withMax
withMin withSum withTrash withTrashed withoutEvents withoutGlobalScope
withoutGlobalScopes
''');

  static final Set<String> _words = _split('''
abstract as assert async await base bool break case catch class const
continue covariant default deferred do double dynamic else enum export
extends extension external factory false final finally for get hide if
implements import in int interface is late library mixin new null num of on
operator part required rethrow return sealed set show static super switch
sync this throw true try type typedef var void when while with yield
''');

  static Set<String> _split(String text) =>
      text.trim().split(RegExp(r'\s+')).toSet();
}
